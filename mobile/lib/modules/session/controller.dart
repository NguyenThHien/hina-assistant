import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hina_mobile/modules/camera/service.dart';
import 'package:hina_mobile/modules/network/connectivity.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/network/manager.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/context.dart';
import 'package:hina_mobile/modules/session/messages.dart';
import 'package:hina_mobile/modules/session/state.dart';
import 'package:hina_mobile/modules/session/timing.dart';
import 'package:hina_mobile/modules/voice/activation.dart';
import 'package:hina_mobile/modules/voice/capture.dart';
import 'package:hina_mobile/modules/voice/playback.dart';

export 'package:hina_mobile/modules/session/state.dart';

/// Cửa vào duy nhất của phiên cho giao diện; chuyển sự kiện đến đúng thành phần.
class SessionController extends ChangeNotifier {
  SessionController({
    required NetworkManager network,
    required CameraManager camera,
    required AudioCapture capture,
    required AudioPlayback playback,
    required Permissions permissions,
    VoiceActivation? voice,
    DeviceConnectivity? connectivity,
    Duration maxListen = const Duration(seconds: 10),
    Duration requestTimeout = const Duration(seconds: 120),
    Duration audioReceiptTimeout = const Duration(seconds: 5),
    Duration ttsFallbackTimeout = const Duration(seconds: 5),
    Duration clarificationResponseTimeout = const Duration(seconds: 8),
    Duration frameInterval = const Duration(milliseconds: 200),
    Duration alertCooldown = const Duration(seconds: 3),
    Duration dangerRepeatGap = const Duration(milliseconds: 1500),
    Duration safetyStatusSettle = const Duration(seconds: 3),
    Duration stillWorkingAfter = const Duration(seconds: 6),
    bool askToEnableSafety = false,
    DateTime Function()? now,
  }) {
    _s = SessionContext(
      network: network,
      camera: camera,
      capture: capture,
      playback: playback,
      permissions: permissions,
      voice: voice,
      connectivity: connectivity,
      askToEnableSafety: askToEnableSafety,
      clock: now ?? DateTime.now,
      onChanged: notifyListeners,
      timing: SessionTiming(
        maxListen: maxListen,
        requestTimeout: requestTimeout,
        audioReceiptTimeout: audioReceiptTimeout,
        ttsFallbackTimeout: ttsFallbackTimeout,
        clarificationResponseTimeout: clarificationResponseTimeout,
        frameInterval: frameInterval,
        alertCooldown: alertCooldown,
        dangerRepeatGap: dangerRepeatGap,
        safetyStatusSettle: safetyStatusSettle,
        stillWorkingAfter: stillWorkingAfter,
      ),
    );
  }

  late final SessionContext _s;
  bool _booted = false;
  StreamSubscription<ServerEvent>? _events;
  StreamSubscription<void>? _wake;
  StreamSubscription<void>? _silence;
  StreamSubscription<bool>? _online;

  SessionState get state => _s.state;
  String get message => _s.message;
  SupportSessionPhase get phase => _s.phase;
  bool get isActive => _s.active;
  bool get confirmationRequired => _s.confirmationRequired;
  bool get speechFailed => _s.responses.speechFailed;
  CameraManager get camera => _s.camera;
  Permissions get permissions => _s.permissions;
  AudioCapture get capture => _s.capture;
  bool get safetyEnabled => _s.safetyEnabled;
  set safetyEnabled(bool value) => _s.safety.setEnabled(value);
  set onSafetyPreferenceChanged(void Function(bool)? listener) =>
      _s.onSafetyPreferenceChanged = listener;

  /// Kiểm tra quyền rồi bắt đầu nhận sự kiện. [askIfMissing] mở hộp thoại quyền.
  Future<void> start({bool askIfMissing = false}) async {
    try {
      final result = await _s.permissions.check();
      await _handlePermission(result);
      if (askIfMissing && result == PermissionResult.denied) {
        await _s.speech.whenIdle;
        if (!_s.paused && !_s.disposed) await _requestPermissions();
      }
    } on Exception {
      _s.fail('Không khởi động được ứng dụng.');
    }
  }

  Future<void> startNewSession() async {
    if (!_s.active && !_s.connection.stopping) {
      if (_s.paused || _s.disposed) return;
      if (!_booted) await start();
    }
    await _s.connection.open();
  }

  /// Nút chính và chạm màn hình: hành động theo trạng thái hiện tại.
  Future<void> toggleListening() async {
    switch (_s.state) {
      case SessionState.needsPermission:
        await _requestPermissions();
      case SessionState.permissionBlocked:
        await _s.permissions.openSettings();
      case SessionState.ready:
      case SessionState.speaking:
      case SessionState.ended:
        _s.listening.silentTurns = 0;
        await _s.listening.start();
      case SessionState.processing:
        _s.announce(sessionBusyMessage);
      case SessionState.listening:
        await _s.listening.finish();
      default:
        break;
    }
  }

  /// Thu hồi phiên ngay khi người dùng bấm, không phải chờ mạng.
  Future<void> requestEndSession() async {
    if (!_s.active) return;
    _s.phase = SupportSessionPhase.ending;
    _s.set(SessionState.processing, sessionEndingMessage);
    await _s.connection.stop(sessionEndedMessage);
  }

  /// Trả lời câu hỏi "kết thúc phiên?" của máy chủ.
  void confirmEndSession(bool confirmed) {
    if (!_s.active || !_s.confirmationRequired) return;
    _s.network.sendControl({'type': 'confirm_end', 'confirmed': confirmed});
    _s.confirmationRequired = false;
    notifyListeners();
  }

  Future<void> retryReadiness() async {
    if (_s.connection.stopping || _s.paused || _s.disposed) return;
    if (_s.active) {
      await _s.connection.stop('Đã dừng phiên để kiểm tra lại thiết bị.');
    }
    await _s.readiness.retry();
  }

  /// Xuống nền: đóng phiên, thu hồi micro và camera.
  Future<void> pause() async {
    if (_s.paused) return;
    _s.paused = true;
    await _s.connection.stop('Phiên đã dừng khi ứng dụng ở nền.');
    await _s.voice?.stop();
    await _s.camera.stop();
  }

  Future<void> resume() async {
    final wasPaused = _s.paused;
    _s.paused = false;
    if (_s.state == SessionState.permissionBlocked) {
      // Người dùng có thể vừa bật quyền trong Cài đặt; chỉ hành động nếu đã được cấp.
      if (await _s.permissions.check() == PermissionResult.granted) {
        await _handlePermission(PermissionResult.granted);
      }
      return;
    }
    if (!wasPaused) return;
    await _s.voice?.start();
  }

  Future<void> _requestPermissions() async {
    try {
      await _handlePermission(await _s.permissions.request(), asked: true);
    } on Exception {
      _s.fail('Không khởi động được ứng dụng.');
    }
  }

  Future<void> _handlePermission(PermissionResult result,
      {bool asked = false}) async {
    if (_s.paused || _s.disposed) return;
    switch (result) {
      case PermissionResult.granted:
        _s.set(SessionState.init, 'Đang khởi động');
        await _boot();
      case PermissionResult.denied:
        final text = asked
            ? permissionDeniedMessage
            : await _s.readiness.askPermissionMessage();
        _s.set(SessionState.needsPermission, text);
        _s.announce(text);
      case PermissionResult.permanentlyDenied:
        _s.set(SessionState.permissionBlocked, permissionDeniedMessage);
        _s.announce(permissionDeniedMessage);
    }
  }

  /// Đăng ký các nguồn sự kiện một lần khi đã đủ quyền.
  Future<void> _boot() async {
    if (!_booted) {
      _booted = true;
      _online = _s.connectivity?.changes
          .distinct()
          .listen(_s.connection.onConnectivity, onError: (Object _) {});
      _events = _s.network.events.listen(_onEvent);
      _wake = _s.voice?.onWake.listen((_) => _s.listening.onWake());
      final detector = _s.voice;
      if (detector is UtteranceActivation) {
        _silence = detector.onSilence.listen(
            (_) => unawaited(_s.listening.finish(endedBySilence: true)));
      }
    }
    await _s.readiness.start();
  }

  void _onEvent(ServerEvent event) {
    if (!_s.active || _s.disposed) return;
    switch (event) {
      case ConnectedEvent():
        unawaited(_s.connection.onConnected());
      case SessionStatusEvent e:
        _s.connection.onStatus(e);
      case ReconnectingEvent e:
        _s.connection.onReconnecting(e.message);
      case DisconnectedEvent():
        _s.connection.onDisconnected();
      case ConnectionFailedEvent e:
        unawaited(_s.connection.stop(e.message, failed: true));
      case SessionEndedEvent():
        unawaited(_s.connection.stop('Đã kết thúc phiên.'));
      case PolicyEvent e:
        _applyPolicy(e.values);
      case AudioReceivedEvent e:
        _s.turn.acknowledge(e.requestId);
      case NluPromptEvent e:
        unawaited(_s.clarification.ask(e));
      case NluPartialResultEvent e:
        _s.turn.onPartial(e);
      case ResultEvent e:
        _s.responses.onResult(e);
      case TtsFallbackEvent e:
        _s.responses.onFallback(e);
      case RequestEvent e:
        e.type == 'SAFETY_CHOICE_RESULT'
            ? _s.safetyQuestion.onChoice(e.data)
            : _s.responses.onRequestEvent(e);
      case ErrorEvent e:
        _s.turn.onError(e);
      case AlertEvent e:
        _s.safety.onAlert(e);
      case AlertClearEvent e:
        _s.safety.onClear(e);
      case SafetyStatusEvent e:
        _s.safety.onStatus(e);
    }
  }

  void _applyPolicy(Map<String, dynamic> values) {
    _s.timing.policy.update(values);
    _s.speech.alertStartTimeout = _s.timing.policy.duration(
        'safety_speech_start_timeout_s', const Duration(milliseconds: 500));
    _s.turn.applyTimeouts();
    if (_s.cameraReady) _s.frames.start();
  }

  @override
  void dispose() {
    _s.disposed = true;
    _s.active = false;
    _s.generation++;
    _s.readiness.dispose();
    _s.connection.dispose();
    _s.safety.dispose();
    _s.listening.dispose();
    _s.clarification.dispose();
    _s.turn.dispose();
    _s.responses.cancelFallback();
    _s.frames.stop();
    unawaited(_events?.cancel());
    unawaited(_online?.cancel());
    unawaited(_wake?.cancel());
    unawaited(_silence?.cancel());
    unawaited(_s.capture.stop());
    unawaited(_s.voice?.stop());
    unawaited(_s.speech.clear());
    unawaited(_s.network.close());
    unawaited(_s.camera.stop());
    super.dispose();
  }
}
