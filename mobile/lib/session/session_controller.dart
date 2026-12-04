import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hina_mobile/audio/audio_capture.dart';
import 'package:hina_mobile/audio/audio_playback.dart';
import 'package:hina_mobile/audio/speech_queue.dart';
import 'package:hina_mobile/camera/camera_manager.dart';
import 'package:hina_mobile/network/network_manager.dart';
import 'package:hina_mobile/network/server_event.dart';
import 'package:hina_mobile/permissions/device_permissions.dart';
import 'package:hina_mobile/voice/voice_activation.dart';

enum SessionState {
  init,
  needsPermission,
  permissionBlocked,
  ready,
  listening,
  waiting,
  disconnected,
  error,
  ended,
}

const _askPermissionMessage =
    'Hina cần camera để nhìn đường và micro để nghe bạn. Vào Cài đặt, chọn Quản lý quyền truy cập.';
const _blockedMessage =
    'Quyền camera hoặc micro đang bị chặn. Vào Cài đặt, chọn Quản lý quyền truy cập.';

/// Khối điều phối trung tâm: quyết định khi nào thu âm, chụp ảnh, gửi, đọc kết quả.
class SessionController extends ChangeNotifier {
  /// Ghép dịch vụ và giới hạn thời gian điều phối phiên.
  SessionController({
    required this.network,
    required this.camera,
    required this.capture,
    required this.playback,
    required this.permissions,
    this.voice,
    this.maxListen = const Duration(seconds: 10),
    this.requestTimeout = const Duration(seconds: 120),
    this.frameInterval = const Duration(milliseconds: 700),
    this.alertCooldown = const Duration(seconds: 3),
    this.dangerRepeatGap = const Duration(milliseconds: 1500),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final NetworkManager network;
  final CameraManager camera;
  final AudioCapture capture;
  final AudioPlayback playback;
  final Permissions permissions;
  final VoiceActivation? voice;
  final Duration maxListen;
  final Duration requestTimeout;
  final Duration frameInterval;
  final Duration alertCooldown;
  final Duration dangerRepeatGap;
  final DateTime Function() _now;

  late final SpeechQueue _speech =
      SpeechQueue(playback, repeatGap: dangerRepeatGap);

  SessionState _state = SessionState.init;
  String _message = 'Đang khởi động';
  int _nextRequestId = 1;
  int? _pendingId;
  int? _listenId; // id của câu hỏi đang thu
  int? _frameFor; // frame kế tiếp gửi đi mang id câu hỏi này
  bool _paused = false;
  bool _booted = false;
  bool _active = false;
  bool _disposed = false;
  bool _startingCapture = false;
  bool _finishingCapture = false;
  bool _stopping = false;
  bool _cameraReady = false;
  bool _confirmationRequired = false;
  int _generation = 0;
  Uint8List? _bufferedAudio;
  final _seenAlerts = <String>{};
  bool? _safetyAvailable;
  bool _capturingFrame = false;
  Future<void>? _frameTask;
  String? _lastAlertKey;
  DateTime? _lastAlertAt;

  Timer? _frameTimer;
  Timer? _listenCap;
  Timer? _timeout;
  StreamSubscription<ServerEvent>? _eventSub;
  StreamSubscription<void>? _wakeSub;
  StreamSubscription<void>? _silenceSub;

  SessionState get state => _state;
  String get message => _message;

  /// Camera và kết nối chỉ hoạt động trong phiên đang mở.
  bool get isActive => _active;

  /// Hiện lựa chọn xác nhận kết thúc phiên cho người dùng.
  bool get confirmationRequired => _confirmationRequired;

  /// Yêu cầu máy chủ xác nhận kết thúc phiên đang mở.
  Future<void> requestEndSession() async {
    if (!_active) return;
    await cancelListening();
    if (_pendingId case final id?) {
      network.sendControl({'type': 'cancel', 'request_id': id});
    }
    _clearPending();
    if (_active) network.sendControl({'type': 'end_session'});
  }

  /// Gửi quyết định của người dùng; chờ máy chủ xác nhận kết thúc phiên.
  void confirmEndSession(bool confirmed) {
    if (!_active || !_confirmationRequired) return;
    network.sendControl({'type': 'confirm_end', 'confirmed': confirmed});
    _confirmationRequired = false;
    notifyListeners();
  }

  /// Bật đọc trạng thái; câu trả lời, lỗi và cảnh báo luôn được đọc.
  bool voiceGuide = true;

  /// Kiểm tra quyền rồi bật phát hiện giọng nói khi ứng dụng ở trước màn hình.
  Future<void> start() async {
    try {
      await _handlePermission(await permissions.check());
    } on Exception {
      _fail('Không khởi động được ứng dụng.');
    }
  }

  /// Bắt đầu phiên mới sau khi phiên trước đã kết thúc.
  Future<void> startNewSession() async {
    if (_active || _paused || _disposed || _stopping) return;
    _active = true;
    _cameraReady = false;
    final generation = ++_generation;
    _seenAlerts.clear();
    _safetyAvailable = null;
    _stopFrames();
    _clearPending();
    _lastAlertKey = null;
    _lastAlertAt = null;
    if (_state != SessionState.listening) {
      _set(SessionState.init, 'Đang kết nối');
    }
    try {
      await Future.wait([
        camera.start().then((_) {
          if (_active && generation == _generation) _cameraReady = true;
        }),
        network.connect(),
      ]);
      if (!_active || generation != _generation) return;
      if (network.isConnected) _onConnected();
    } on Exception {
      if (generation == _generation) {
        await _stopSession('Không mở được phiên. Hãy thử lại.');
      }
    }
  }

  /// Bắt đầu hoặc gửi lượt nói; thiếu quyền thì xin quyền hoặc mở Cài đặt.
  Future<void> toggleListening() async {
    switch (_state) {
      case SessionState.needsPermission:
        await _requestPermissions();
      case SessionState.permissionBlocked:
        await permissions.openSettings();
      case SessionState.ready:
      case SessionState.ended:
        await _startListening();
      case SessionState.listening:
        await _finishListening();
      default:
        break;
    }
  }

  /// Xin quyền và cập nhật trạng thái phiên.
  Future<void> _requestPermissions() async {
    try {
      await _handlePermission(await permissions.request());
    } on Exception {
      _fail('Không khởi động được ứng dụng.');
    }
  }

  /// Bật bộ phát hiện hoặc hướng dẫn cấp quyền.
  Future<void> _handlePermission(PermissionResult result) async {
    if (_paused || _disposed) return;
    switch (result) {
      case PermissionResult.granted:
        _set(SessionState.init, 'Đang khởi động');
        await _boot();
      case PermissionResult.denied:
        _set(SessionState.needsPermission, _askPermissionMessage);
        _announce(_askPermissionMessage);
      case PermissionResult.permanentlyDenied:
        _set(SessionState.permissionBlocked, _blockedMessage);
        _announce(_blockedMessage);
    }
  }

  /// Đăng ký sự kiện một lần rồi bật phát hiện giọng nói.
  Future<void> _boot() async {
    if (!_booted) {
      _booted = true;
      _eventSub = network.events.listen(_onEvent);
      _wakeSub = voice?.onWake.listen((_) {
        if ((_state == SessionState.ready || _state == SessionState.ended) &&
            !_paused &&
            !_speech.isSpeaking) {
          unawaited(_startListening(fromVoice: true));
        }
      });
      final detector = voice;
      if (detector is UtteranceActivation) {
        _silenceSub =
            detector.onSilence.listen((_) => unawaited(_finishListening()));
      }
    }
    await voice?.start();
    if (!_active) {
      _set(SessionState.ended, 'Đang chờ. Nói hoặc bấm Bắt đầu trò chuyện.');
      _announce(_message);
    }
  }

  /// Dừng lượt nói và nhả thiết bị khi ứng dụng xuống nền.
  Future<void> pause() async {
    if (_paused) return;
    _paused = true;
    await _stopSession('Phiên đã dừng khi ứng dụng ở nền.');
    await voice?.stop(); // không nghe khi app ở nền
    await camera.stop();
  }

  /// Bật lại phát hiện giọng nói khi trở về ứng dụng; chờ mở phiên mới.
  Future<void> resume() async {
    final wasPaused = _paused;
    _paused = false;
    if (_state == SessionState.permissionBlocked) {
      // Người dùng có thể vừa bật quyền trong Cài đặt; chỉ hành động nếu đã được cấp.
      if (await permissions.check() == PermissionResult.granted) {
        await _handlePermission(PermissionResult.granted);
      }
      return;
    }
    if (!wasPaused) return;
    await voice?.start();
  }

  /// Thu câu hỏi, mở phiên nếu cần và lấy ảnh tương ứng.
  Future<void> _startListening({bool fromVoice = false}) async {
    if (_startingCapture || _paused || _disposed || _stopping) return;
    _startingCapture = true;
    final generation = _generation;
    try {
      await _speech.clear();
      await capture.start(fromVoice: fromVoice);
      if (_disposed || _paused || generation != _generation) {
        await capture.stop();
        return;
      }
    } on Exception {
      _fail('Không thu được âm thanh.');
      return;
    } finally {
      _startingCapture = false;
    }
    _listenId = _frameFor = _nextRequestId++;
    _set(
        SessionState.listening,
        fromVoice
            ? 'Đang ghi âm. Dừng nói 1 giây để gửi hoặc bấm Dừng và gửi. Tổng tối đa 10 giây kể cả đoạn đệm.'
            : 'Đang ghi âm. Bấm Dừng và gửi khi nói xong. Tổng tối đa 10 giây kể cả đoạn đệm.');
    _listenCap = Timer(maxListen, () => unawaited(_finishListening()));
    // Ảnh của câu hỏi chụp ngay lúc kích hoạt; nếu đang chụp dở thì khung đó mang id.
    if (!_active) {
      unawaited(startNewSession());
    } else {
      await _sendFrame();
    }
  }

  /// Dừng thu, gửi âm thanh và đặt hạn chờ kết quả.
  Future<void> _finishListening() async {
    if (_state != SessionState.listening || _finishingCapture) return;
    _finishingCapture = true;
    _listenCap?.cancel();
    final generation = _generation;
    Uint8List audio;
    try {
      audio = await capture.stop();
    } on Exception {
      if (_active && generation == _generation) {
        _listenId = _frameFor = null;
        _set(SessionState.ready, 'Không thu được âm thanh. Hãy thử lại.');
        _speech.announce(_message);
      }
      return;
    } finally {
      _finishingCapture = false;
    }
    if (_state != SessionState.listening ||
        !_active ||
        generation != _generation) {
      return;
    }
    final id = _listenId;
    _listenId = null;
    if (audio.isEmpty || id == null) {
      _set(SessionState.ready, 'Chưa thu được âm thanh. Bạn nói lại nhé.');
      _speech.announce(_message);
      return;
    }
    _set(SessionState.waiting, 'Đã dừng ghi âm. Đang xử lý yêu cầu.');
    _announce(_message);
    _pendingId = id;
    _frameFor = id; // Lấy ảnh lúc nói xong, tránh xử lý ảnh cũ từ đầu lượt thu.
    _bufferedAudio = audio;
    _timeout = Timer(requestTimeout, _onTimeout);
    await _submitBuffered();
  }

  /// Rời màn ghi âm giữa chừng: bỏ đoạn đang thu, không gửi.
  Future<void> cancelListening() async {
    if (_state != SessionState.listening) return;
    _listenCap?.cancel();
    _listenId = _frameFor = null;
    _set(SessionState.ready, 'Sẵn sàng');
    await capture.stop();
  }

  /// Chuyển sự kiện máy chủ đến bộ xử lý của phiên.
  void _onEvent(ServerEvent event) {
    if (!_active || _disposed) return;
    switch (event) {
      case ConnectedEvent():
        _onConnected();
      case DisconnectedEvent():
        _onDisconnected();
      case ResultEvent r:
        _onResult(r);
      case AlertEvent a:
        _onAlert(a);
      case ErrorEvent e:
        _onError(e);
      case PongEvent():
        break;
      case SessionEndedEvent():
        if (_active) unawaited(_stopSession('Đã kết thúc phiên.'));
      case SafetyStatusEvent s:
        if (_safetyAvailable != s.available) {
          _safetyAvailable = s.available;
          _speech.warning(s.message);
        }
      case AlertClearEvent a:
        if (a.eventId == null) {
          _seenAlerts.clear();
        } else {
          _seenAlerts.remove(a.eventId);
        }
    }
  }

  /// Bật gửi ảnh khi camera và kết nối đều sẵn sàng.
  void _onConnected() {
    if (!_active || !_cameraReady || _paused) return;
    if (_state == SessionState.init || _state == SessionState.disconnected) {
      _set(SessionState.ready, 'Sẵn sàng');
      _announce('Sẵn sàng');
    }
    if (!_paused) _startFrames();
    unawaited(_sendFrame().then((_) => _submitBuffered()));
  }

  /// Gửi âm thanh đang chờ sau ảnh của cùng câu hỏi.
  Future<void> _submitBuffered() async {
    final audio = _bufferedAudio;
    final id = _pendingId;
    if (!_active ||
        !_cameraReady ||
        !network.isConnected ||
        audio == null ||
        id == null) {
      return;
    }
    final generation = _generation;
    if (_frameFor != null) await _sendFrame();
    if (!_active ||
        generation != _generation ||
        _pendingId != id ||
        _bufferedAudio == null) {
      return;
    }
    _bufferedAudio = null;
    network.sendAudio(id, audio);
  }

  /// Hủy việc đang chờ và dừng phiên bị mất kết nối.
  void _onDisconnected() {
    if (!_active) return;
    if (_state == SessionState.disconnected) {
      return; // mỗi lần retry hỏng lại phát sự kiện
    }
    _stopFrames();
    _clearPending();
    _listenCap?.cancel();
    if (_state == SessionState.listening) unawaited(capture.stop());
    unawaited(_stopSession('Mất kết nối. Nói hoặc bấm Bắt đầu để thử lại.'));
  }

  /// Nhận kết quả đúng yêu cầu và xếp lượt đọc.
  void _onResult(ResultEvent r) {
    if (r.requestId != _pendingId &&
        !(r.requestId == 0 &&
            (r.intent == 'END_SESSION' || r.intent == 'CONTINUE_SESSION'))) {
      return;
    }
    _clearPending();
    if (r.intent == 'END_SESSION' && !r.confirmationRequired) {
      _onEnded(r.text);
      return;
    }
    _confirmationRequired = r.confirmationRequired;
    if (r.warning case final warning?) _speech.warning(warning);
    _set(SessionState.ready, r.text);
    _speech.result(r.text, audio: r.audio);
  }

  /// Server đã kết thúc phiên: dừng mọi hoạt động, đọc lời tạm biệt, không tự kết nối lại.
  void _onEnded(String text) {
    unawaited(_stopSession(text));
  }

  /// Dừng phiên, nhả từng thiết bị rồi trở về chờ giọng nói.
  Future<void> _stopSession(String text) async {
    if (_stopping) return;
    _stopping = true;
    _active = false;
    _cameraReady = false;
    _generation++;
    _confirmationRequired = false;
    _stopFrames();
    _clearPending();
    _listenCap?.cancel();
    _listenId = _frameFor = null;
    _set(SessionState.ended, text);
    var failed = false;

    /// Ghi nhận lỗi giải phóng để tiếp tục dọn tài nguyên còn lại.
    Future<void> release(Future<void> Function() action) async {
      try {
        await action();
      } on Exception {
        failed = true;
      }
    }

    try {
      await release(() async {
        await capture.stop();
      });
      await Future.wait([
        release(network.endSession),
        release(camera.stop),
        release(() async {
          await voice?.stop();
        }),
      ]);
      if (!_paused && !_disposed) {
        await release(() async {
          await voice?.start();
        });
        final status = failed
            ? '$text Không giải phóng được một thiết bị. Hãy thử lại.'
            : text;
        _set(SessionState.ended, status);
        unawaited(_speech.sayNow(status));
      }
    } finally {
      _stopping = false;
    }
  }

  /// Báo lỗi yêu cầu đang chờ và trở về sẵn sàng.
  void _onError(ErrorEvent e) {
    if (e.requestId == null || e.requestId != _pendingId) return;
    _clearPending();
    _set(SessionState.ready, e.message);
    _speech.announce(_message);
  }

  /// Lọc cảnh báo trùng và đọc theo mức nguy hiểm.
  void _onAlert(AlertEvent a) {
    if (!_active) return;
    final eventKey = a.eventId ?? '${a.level}/${a.label}/${a.direction}';
    if (a.level == 'clear') {
      _seenAlerts.remove(eventKey);
      return;
    }
    if (!_seenAlerts.add(eventKey)) return;
    if (_seenAlerts.length > 128) _seenAlerts.remove(_seenAlerts.first);
    final key = '${a.level}/${a.label}/${a.direction}';
    final now = _now();
    final last = _lastAlertAt;
    if (key == _lastAlertKey &&
        last != null &&
        now.difference(last) < alertCooldown) {
      return;
    }
    _lastAlertKey = key;
    _lastAlertAt = now;
    if (a.level == 'danger') {
      _speech.danger(a.speech);
    } else {
      _speech.warning(a.speech);
    }
  }

  /// Hủy yêu cầu quá hạn và hướng dẫn thử lại.
  void _onTimeout() {
    if (_pendingId == null) return;
    network.sendControl({'type': 'cancel', 'request_id': _pendingId!});
    _clearPending();
    _set(SessionState.ready, 'Máy chủ phản hồi chậm, bạn thử lại nhé');
    _speech.announce('Máy chủ phản hồi chậm, bạn thử lại nhé');
  }

  /// Xóa yêu cầu, âm thanh đệm và hạn chờ.
  void _clearPending() {
    _pendingId = null;
    _bufferedAudio = null;
    _timeout?.cancel();
  }

  /// Bật nhịp gửi ảnh định kỳ cho bộ cảnh báo.
  void _startFrames() {
    _frameTimer?.cancel();
    _frameTimer = Timer.periodic(frameInterval, (_) => unawaited(_sendFrame()));
  }

  /// Dừng nhịp gửi ảnh định kỳ.
  void _stopFrames() {
    _frameTimer?.cancel();
    _frameTimer = null;
  }

  /// Dùng chung lượt chụp đang chạy để tránh chụp chồng.
  Future<void> _sendFrame() {
    if (_frameTask case final task?) return task;
    final task = _captureFrame();
    _frameTask = task;
    return task.whenComplete(() => _frameTask = null);
  }

  /// Chụp và gửi ảnh nếu phiên vẫn còn hiệu lực.
  Future<void> _captureFrame() async {
    if (_capturingFrame || !network.isConnected || !_active || _paused) return;
    final generation = _generation;
    _capturingFrame = true;
    try {
      final image = await _captureOrNull();
      if (image == null || !_active || generation != _generation || _paused) {
        return;
      }
      // Frame đầu sau khi kích hoạt là ảnh của câu hỏi; còn lại (id 0) chỉ cho Safety.
      network.sendImage(_frameFor ?? 0, image);
      _frameFor = null;
    } finally {
      _capturingFrame = false;
    }
  }

  /// Chụp ảnh; trả null khi thiết bị chưa chụp được.
  Future<Uint8List?> _captureOrNull() async {
    try {
      return await camera.capture();
    } on Exception {
      return null;
    }
  }

  /// Đọc trạng thái khi bật hướng dẫn giọng nói.
  void _announce(String text) {
    if (voiceGuide) _speech.announce(text);
  }

  /// Chuyển sang trạng thái lỗi và đọc thông báo.
  void _fail(String message) {
    _set(SessionState.error, message);
    _speech.announce(message);
  }

  /// Cập nhật trạng thái, thông báo và giao diện.
  void _set(SessionState state, String message) {
    if (_disposed) return;
    if (kDebugMode && _state != state) debugPrint('Hina: ${state.name}');
    if (network.isConnected) {
      network.sendControl({
        'type': 'client_state',
        'state': state.name,
        'message': message,
        'request_id': _pendingId ?? _listenId ?? 0,
      });
    }
    _state = state;
    _message = message;
    notifyListeners();
  }

  /// Hủy bộ nghe và giải phóng tài nguyên khi đóng thành phần.
  @override
  void dispose() {
    _disposed = true;
    _active = false;
    _generation++;
    _stopFrames();
    _listenCap?.cancel();
    _timeout?.cancel();
    unawaited(_eventSub?.cancel());
    unawaited(_wakeSub?.cancel());
    unawaited(_silenceSub?.cancel());
    unawaited(capture.stop());
    unawaited(voice?.stop());
    unawaited(_speech.clear());
    unawaited(network.close());
    unawaited(camera.stop());
    super.dispose();
  }
}
