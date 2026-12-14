import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:hina_mobile/app/policy.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/network/failure.dart';
import 'package:hina_mobile/modules/network/manager.dart';
import 'package:hina_mobile/modules/network/protocol.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

const sessionRequestTimeout = Duration(seconds: 8);
const sessionRetryDelay = Duration(seconds: 2);
const sessionReconnectDelays = [
  Duration(seconds: 1),
  Duration(seconds: 2),
  Duration(seconds: 4)
];
const safetyHeartbeatInterval = Duration(seconds: 2);
const idleHeartbeatInterval = Duration(seconds: 10);
const _cannotStartMessage = 'Không thể bắt đầu phiên hỗ trợ. Vui lòng thử lại.';

class HttpWsNetworkManager implements NetworkManager {
  HttpWsNetworkManager(this.baseUrl,
      {http.Client? client,
      this.heartbeatInterval,
      this.disabledHeartbeatInterval = idleHeartbeatInterval,
      this.requestTimeout = sessionRequestTimeout,
      this.retryDelay = sessionRetryDelay,
      this.reconnectDelays = sessionReconnectDelays,
      this.pongTimeout = sessionRequestTimeout})
      : _client = client ?? http.Client();

  final String baseUrl;
  final Duration? heartbeatInterval;
  final Duration disabledHeartbeatInterval;
  final Duration requestTimeout;
  final Duration retryDelay;
  final List<Duration> reconnectDelays;
  final Duration pongTimeout;
  final http.Client _client;
  final _events = StreamController<ServerEvent>.broadcast();
  WebSocketChannel? _channel;
  String? _sessionId;
  String? _token;
  String? _connectionId;
  int? _serverTimeMs;
  final _serverElapsed = Stopwatch();
  bool _closed = false;
  bool _ended = false;
  bool _connected = false;
  bool _safetyEnabled = true;
  int _generation = 0;
  int _socketGeneration = 0;
  Future<void>? _opening;
  Timer? _heartbeat;
  Timer? _pongDeadline;
  Frame? _tts;
  Completer<void>? _activation;
  Completer<void>? _cancelWait;
  final _pendingCreates = <Future<http.Response>>{};
  final _policy = RuntimePolicy();
  bool _online = true;
  Completer<void>? _onlineSignal;

  /// Chờ có Internet trước khi tính lượt nối lại, hủy chờ khi người dùng kết thúc.
  @override
  void updateConnectivity(bool online) {
    _online = online;
    if (online) {
      final signal = _onlineSignal;
      _onlineSignal = null;
      if (signal != null && !signal.isCompleted) signal.complete();
    } else if (_connected) {
      _onDown(_generation);
    }
  }

  /// Cùng cấu hình công khai áp dụng cho HTTP, kích hoạt và heartbeat.
  void _applyPolicy(Map<String, dynamic> values) {
    _policy.update(values);
    _emit(PolicyEvent(values));
    if (_connected) _startHeartbeat();
  }

  @override
  Stream<ServerEvent> get events => _events.stream;
  @override
  bool get isConnected => _connected;
  @override
  String? get sessionId => _sessionId;
  bool _current(int generation) =>
      !_closed && !_ended && generation == _generation;
  void _emit(ServerEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  @override
  void configureSession({required bool safetyEnabled}) {
    _safetyEnabled = safetyEnabled;
    if (_connected) _startHeartbeat();
  }

  NetworkFailure _failure(Object error) {
    if (error is NetworkFailure) return error;
    if (error is SocketException &&
        {101, 100, 10051, 10050}.contains(error.osError?.errorCode)) {
      return const NetworkFailure('OFFLINE',
          'Không có kết nối Internet. Vui lòng kiểm tra Wi-Fi hoặc dữ liệu di động.');
    }
    return const NetworkFailure('SERVER_UNAVAILABLE',
        'Không thể kết nối với máy chủ Hina. Vui lòng thử lại sau.');
  }

  Map<String, dynamic> _body(http.Response response) {
    if (response.statusCode >= 400) {
      if ({404, 410}.contains(response.statusCode)) {
        throw const NetworkFailure('SESSION_EXPIRED',
            'Phiên hỗ trợ không còn hiệu lực. Vui lòng bắt đầu phiên mới.');
      }
      if (response.statusCode == 401 || response.statusCode == 403) {
        throw const NetworkFailure('AUTH_FAILED',
            'Không thể xác thực kết nối. Vui lòng bắt đầu lại phiên hỗ trợ.');
      }
      if (response.statusCode == 400 || response.statusCode == 422) {
        throw const NetworkFailure('INVALID_REQUEST', _cannotStartMessage);
      }
      if (response.statusCode == 429 || response.statusCode == 503) {
        throw const NetworkFailure(
            'SERVER_BUSY', 'Hệ thống đang quá tải. Vui lòng thử lại sau.');
      }
      throw const NetworkFailure(
          'SERVER_ERROR', 'Hệ thống đang gặp sự cố. Vui lòng thử lại sau.');
    }
    final value = jsonDecode(response.body);
    if (value is! Map<String, dynamic>) {
      throw const NetworkFailure('INVALID_RESPONSE',
          'Phản hồi máy chủ không hợp lệ. Vui lòng thử lại.');
    }
    return value;
  }

  Future<void> _wait(Duration delay, [int? generation]) async {
    final cancel = _cancelWait;
    await Future.any(
        [Future<void>.delayed(delay), if (cancel != null) cancel.future]);
    if (generation != null && !_current(generation)) {
      throw const NetworkFailure('CANCELLED', 'Phiên hỗ trợ đã kết thúc.');
    }
  }

  Future<Map<String, dynamic>> _retryHttp(
      Future<http.Response> Function() request,
      {int? generation}) async {
    for (var attempt = 0;; attempt++) {
      try {
        return _body(await request().timeout(
            _policy.duration('session_request_timeout_s', requestTimeout)));
      } catch (error) {
        final failure = _failure(error);
        if (attempt >= _policy.count('session_retry_attempts', 2) ||
            {'SESSION_EXPIRED', 'AUTH_FAILED', 'INVALID_RESPONSE'}
                .contains(failure.code) ||
            (generation != null && !_current(generation))) {
          throw failure;
        }
        await _wait(
            _policy.duration('session_retry_delay_s', retryDelay), generation);
      }
    }
  }

  @override
  Future<Map<String, dynamic>> checkReadiness(
      {bool safetyEnabled = true}) async {
    final data = await _retryHttp(() => _client
        .get(Uri.parse('$baseUrl/readiness')));
    if (data['client_policy'] case final Map<String, dynamic> policy) {
      _applyPolicy(policy);
    }
    return data;
  }

  @override
  Future<void> connect() {
    if (_closed || _connected) return Future<void>.value();
    if (_opening != null) return _opening!;
    _ended = false;
    _cancelWait = Completer<void>();
    final generation = ++_generation;
    final task = _open(generation);
    _opening = task;
    return task.whenComplete(() {
      if (generation == _generation) _opening = null;
    });
  }

  Future<void> _open(int generation) async {
    try {
      final requestId = '${DateTime.now().microsecondsSinceEpoch}-$generation';
      final payload = jsonEncode({
        'request_id': requestId,
        'config': {'safety_enabled': _safetyEnabled}
      });
      final body = await _retryHttp(() {
        final request = _createSession(payload, generation);
        _pendingCreates.add(request);
        unawaited(request
            .then<void>((_) {}, onError: (Object _) {})
            .whenComplete(() => _pendingCreates.remove(request)));
        return request;
      }, generation: generation);
      if (!_current(generation)) return;
      if (body case {'session_id': String id, 'token': String token}) {
        _sessionId = id;
        _token = token;
      } else {
        throw const NetworkFailure('INVALID_RESPONSE', _cannotStartMessage);
      }
      if (body['client_policy'] case final Map<String, dynamic> policy) {
        _applyPolicy(policy);
      }
      await _connectSocket(generation, initial: true);
    } catch (error) {
      if (!_current(generation)) return;
      final failure = _failure(error);
      // Chưa có phiên mà Server im lặng: điều người dùng cần biết là chưa bắt đầu được.
      _failed(_sessionId == null && failure.code == 'SERVER_UNAVAILABLE'
          ? const NetworkFailure('SESSION_START_FAILED', _cannotStartMessage)
          : failure);
    }
  }

  Future<http.Response> _createSession(String payload, int generation) async {
    final response = await _client.post(Uri.parse('$baseUrl/sessions'),
        headers: {'Content-Type': 'application/json'}, body: payload);
    // Thu hồi phiên được tạo sau khi người dùng đã kết thúc.
    if (!_current(generation) && response.statusCode < 300) {
      try {
        final lateBody = jsonDecode(response.body) as Map<String, dynamic>;
        await _delete(
            lateBody['session_id'] as String, lateBody['token'] as String);
      } catch (_) {}
    }
    return response;
  }

  Future<void> _connectSocket(int generation, {bool initial = false}) async {
    final delays =
        _policy.durations('connection_retry_delays_s', reconnectDelays);
    Object lastError = const NetworkFailure('CONNECT_FAILED',
        'Không thể khôi phục kết nối. Phiên hỗ trợ sẽ kết thúc.');
    for (var attempt = 0; attempt <= delays.length; attempt++) {
      if (!_online) {
        final signal = _onlineSignal ??= Completer<void>();
        await Future.any<void>(
            [signal.future, if (_cancelWait != null) _cancelWait!.future]);
        if (!_current(generation)) return;
      }
      if (!initial || attempt > 0) {
        if (attempt == 0) continue;
        await _wait(delays[attempt - 1], generation);
      }
      if (!_current(generation)) return;
      final socketGeneration = ++_socketGeneration;
      _serverTimeMs = null;
      _serverElapsed.stop();
      WebSocketChannel? channel;
      try {
        final base = Uri.parse(baseUrl);
        final wsUrl = base.replace(
            scheme: base.scheme == 'https' ? 'wss' : 'ws', path: '/ws');
        channel = IOWebSocketChannel.connect(wsUrl,
            headers: {'Authorization': 'Bearer $_token'},
            connectTimeout:
                _policy.duration('session_request_timeout_s', requestTimeout));
        _channel = channel;
        final acknowledged = Completer<void>();
        channel.stream.listen((dynamic message) {
          if (!_current(generation) || socketGeneration != _socketGeneration) {
            return;
          }
          if (message is String) {
            try {
              final j = jsonDecode(message);
              if (j is Map<String, dynamic> &&
                  j['type'] == 'SESSION_CONNECTED' &&
                  j['connection_id'] is String) {
                _connectionId = j['connection_id'] as String;
                final serverTime = j['server_time_ms'];
                if (serverTime is int && serverTime > 0) {
                  _serverTimeMs = serverTime;
                  _serverElapsed
                    ..reset()
                    ..start();
                }
                _connected = true;
                _tts = null;
                _startHeartbeat();
                _emit(const ConnectedEvent());
                if (!acknowledged.isCompleted) acknowledged.complete();
                return;
              }
            } catch (_) {}
          }
          _onMessage(message);
        }, onDone: () {
          if (!acknowledged.isCompleted) {
            acknowledged.completeError(const NetworkFailure(
                'CONNECT_FAILED', 'Không thể kết nối với máy chủ Hina.'));
          }
          if (_current(generation) &&
              socketGeneration == _socketGeneration &&
              _connected) {
            _onDown(generation);
          }
        }, onError: (Object error) {
          if (!acknowledged.isCompleted) acknowledged.completeError(error);
          if (_current(generation) &&
              socketGeneration == _socketGeneration &&
              _connected) {
            _onDown(generation);
          }
        });
        // Đăng ký chờ ACK ngay để lỗi socket không trở thành lỗi bất đồng bộ ngoài luồng.
        await Future.wait([channel.ready, acknowledged.future]).timeout(
            _policy.duration('session_request_timeout_s', requestTimeout));
        if (!_current(generation)) {
          await channel.sink.close();
          return;
        }
        return;
      } catch (error) {
        lastError = error;
        ++_socketGeneration;
        _connected = false;
        _channel = null;
        unawaited(channel?.sink.close());
        if (attempt < delays.length && _current(generation)) {
          _emit(const ReconnectingEvent(
              'Hina đang thử kết nối lại. Vui lòng chờ.'));
        }
      }
    }
    if (_current(generation)) {
      try {
        await sessionStatus();
      } catch (error) {
        lastError = error;
      }
      throw _connectFailure(lastError, initial: initial);
    }
  }

  /// Hết lượt thử: giữ nguyên nhân rõ ràng, còn lại nói theo giai đoạn đang dở.
  NetworkFailure _connectFailure(Object error, {required bool initial}) {
    final failure = _failure(error);
    if ({'SESSION_EXPIRED', 'AUTH_FAILED', 'OFFLINE'}.contains(failure.code)) {
      return failure;
    }
    return NetworkFailure(
        'CONNECT_FAILED',
        initial
            ? 'Không thể kết nối với máy chủ. Phiên hỗ trợ không thể bắt đầu.'
            : 'Không thể khôi phục kết nối. Phiên hỗ trợ sẽ kết thúc.');
  }

  void _startHeartbeat() {
    _heartbeat?.cancel();
    _pongDeadline?.cancel();
    _heartbeat = Timer.periodic(
        _safetyEnabled
            ? heartbeatInterval ??
                _policy.duration(
                    'heartbeat_interval_s', safetyHeartbeatInterval)
            : _policy.duration(
                'heartbeat_disabled_interval_s', disabledHeartbeatInterval),
        (_) {
      if (!_connected) return;
      sendControl({'type': 'ping'});
      _pongDeadline ??= Timer(
          _policy.duration('heartbeat_timeout_s', pongTimeout),
          () => _onDown(_generation));
    });
  }

  /// Hạn dùng do Server ghi theo giờ của nó; đổi sang giờ điện thoại để so được.
  void _toPhoneClock(Map<String, dynamic> j) {
    final serverTime = _serverTimeMs;
    if (serverTime == null) return;
    final ahead = (DateTime.now().millisecondsSinceEpoch -
            serverTime -
            _serverElapsed.elapsedMilliseconds) /
        1000;
    final parts = j['parts'];
    for (final item in [j, if (parts is List) ...parts]) {
      if (item is Map && item['expires_at'] is num) {
        item['expires_at'] = (item['expires_at'] as num) + ahead;
      }
    }
  }

  void _onMessage(dynamic message) {
    if (message is List<int>) {
      try {
        final frame = decodeFrame(Uint8List.fromList(message));
        if (frame.kind == Kind.tts) _tts = frame;
      } on ProtocolException {/* Bỏ khung hỏng. */}
      return;
    }
    if (message is! String) return;
    try {
      final j = jsonDecode(message);
      if (j is! Map<String, dynamic>) return;
      if (j['connection_id'] != null && j['connection_id'] != _connectionId) {
        return;
      }
      if (j['type'] == 'pong') {
        _pongDeadline?.cancel();
        _pongDeadline = null;
      }
      if (j['type'] == 'SESSION_TEST_FAILED') {
        final pending = _activation;
        if (pending != null && !pending.isCompleted) {
          final message = j['message'];
          pending.completeError(NetworkFailure(
              'SESSION_TEST_FAILED',
              message is String && message.trim().isNotEmpty
                  ? message
                  : 'Server chưa xác nhận dữ liệu kiểm tra thiết bị. Vui lòng bấm Kiểm tra lại.'));
        }
      }
      _toPhoneClock(j);
      var event = ServerEvent.fromJson(j);
      if (event is SessionStatusEvent &&
          event.state == 'ACTIVE' &&
          j['connection_id'] == _connectionId) {
        final pending = _activation;
        if (pending != null && !pending.isCompleted) pending.complete();
      }
      if (event is ResultEvent) {
        final tts = _tts;
        _tts = null;
        if (tts != null && tts.requestId == event.requestId) {
          event = event.withAudio(tts.payload);
        }
      }
      if (event != null) _emit(event);
    } catch (_) {/* Bỏ thông điệp sai định dạng. */}
  }

  @override
  Future<void> activate(Uint8List image, Uint8List audio,
      {DateTime? capturedAt,
      Future<SessionValidationInputs> Function()? refreshInputs}) async {
    final generation = _generation;
    final connectionId = _connectionId;
    if (!_connected || connectionId == null) {
      throw const NetworkFailure('NOT_CONNECTED', 'Kết nối chưa sẵn sàng.');
    }
    final retries = _policy.count('session_retry_attempts', 2);
    for (var attempt = 0; attempt <= retries; attempt++) {
      if (attempt > 0 && refreshInputs != null) {
        await _wait(
            _policy.duration(
                'capture_interval_s', const Duration(milliseconds: 200)),
            generation);
        final fresh = await refreshInputs().timeout(
            _policy.duration('session_request_timeout_s', requestTimeout));
        image = fresh.image;
        audio = fresh.audio;
        capturedAt = fresh.capturedAt;
      }
      if (!_current(generation) || connectionId != _connectionId) {
        throw const NetworkFailure(
            'CANCELLED', 'Kết nối đã thay đổi. Vui lòng thử lại.');
      }
      final pending = Completer<void>();
      _activation = pending;
      sendImage(0, image, capturedAt: capturedAt);
      sendControl({
        'type': 'SESSION_READY',
        'connection_id': connectionId,
        'audio': base64Encode(audio)
      });
      try {
        await pending.future.timeout(
            _policy.duration('session_request_timeout_s', requestTimeout));
        return;
      } on TimeoutException {
        for (var query = 0; query < retries; query++) {
          if (!_current(generation) || connectionId != _connectionId) break;
          try {
            final status = await sessionStatus();
            if (status['state'] == 'ACTIVE' &&
                status['connection_id'] == connectionId) {
              return;
            }
          } on NetworkFailure catch (error) {
            if (error.code == 'SESSION_EXPIRED') rethrow;
          }
        }
        throw const NetworkFailure('ACTIVATION_FAILED',
            'Không thể kích hoạt phiên hỗ trợ. Vui lòng thử lại.');
      } on NetworkFailure catch (error) {
        if (error.code != 'SESSION_TEST_FAILED' || attempt == retries) rethrow;
      } finally {
        if (identical(_activation, pending)) _activation = null;
      }
    }
  }

  @override
  Future<Map<String, dynamic>> sessionStatus() async {
    final id = _sessionId;
    if (id == null) {
      throw const NetworkFailure('SESSION_EXPIRED',
          'Phiên hỗ trợ không còn hiệu lực. Vui lòng bắt đầu phiên mới.');
    }
    try {
      final data = _body(await _client.get(Uri.parse('$baseUrl/sessions/$id'),
          headers: {
            'Authorization': 'Bearer $_token'
          }).timeout(
          _policy.duration('session_request_timeout_s', requestTimeout)));
      final event = ServerEvent.fromJson({...data, 'type': 'SESSION_STATUS'});
      if (event != null) _emit(event);
      return data;
    } catch (error) {
      throw _failure(error);
    }
  }

  void _failed(NetworkFailure failure) {
    _emit(ConnectionFailedEvent(failure.message,
        expired: failure.code == 'SESSION_EXPIRED'));
  }

  void _onDown(int generation) {
    if (!_current(generation) || !_connected) return;
    _connected = false;
    ++_socketGeneration;
    _heartbeat?.cancel();
    _pongDeadline?.cancel();
    _pongDeadline = null;
    _tts = null;
    final channel = _channel;
    _channel = null;
    unawaited(channel?.sink.close());
    final activation = _activation;
    if (activation != null && !activation.isCompleted) {
      activation.completeError(const NetworkFailure(
          'DISCONNECTED', 'Mất kết nối với máy chủ Hina.'));
    }
    _emit(const DisconnectedEvent());
    _emit(const ReconnectingEvent(
        'Mất kết nối với máy chủ. Hina đang thử kết nối lại. Vui lòng không dựa vào Hina để phát hiện vật cản.'));
    unawaited(_connectSocket(generation).catchError((Object error) {
      if (_current(generation)) _failed(_failure(error));
    }));
  }

  @override
  void sendAudio(int requestId, Uint8List pcm) {
    if (_connected) _channel?.sink.add(encodeFrame(Kind.audio, requestId, pcm));
  }

  @override
  void sendImage(int frameId, Uint8List jpeg, {DateTime? capturedAt}) {
    if (!_connected) return;
    final payload = Uint8List(8 + jpeg.length);
    final now = DateTime.now();
    final at = capturedAt ?? now;
    // Giữ tuổi ảnh và tính cả thời gian nén; không so trực tiếp hai đồng hồ thiết bị.
    final serverTime = _serverTimeMs;
    final timestamp = serverTime == null
        ? at.millisecondsSinceEpoch
        : serverTime +
            _serverElapsed.elapsedMilliseconds -
            now.difference(at).inMilliseconds;
    ByteData.sublistView(payload).setUint64(0, timestamp, Endian.big);
    payload.setRange(8, payload.length, jpeg);
    _channel?.sink.add(encodeFrame(Kind.timedImage, frameId, payload));
  }

  @override
  void sendControl(Map<String, Object> message) {
    if (_connected) _channel?.sink.add(jsonEncode(message));
  }

  Future<void> _delete(String id, String token) async {
    try {
      await _client.delete(Uri.parse('$baseUrl/sessions/$id'), headers: {
        'Authorization': 'Bearer $token'
      }).timeout(_policy.duration('session_request_timeout_s', requestTimeout));
    } catch (_) {/* Máy chủ tự thu hồi khi phiên hết hạn. */}
  }

  @override
  Future<void> endSession() async {
    _ended = true;
    ++_generation;
    ++_socketGeneration;
    _opening = null;
    if (_cancelWait case final cancel? when !cancel.isCompleted) {
      cancel.complete();
    }
    _heartbeat?.cancel();
    _pongDeadline?.cancel();
    _pongDeadline = null;
    _connected = false;
    _tts = null;
    final pending = _activation;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(
          const NetworkFailure('CANCELLED', 'Phiên hỗ trợ đã kết thúc.'));
    }
    final id = _sessionId;
    final token = _token;
    if (id != null && token != null) await _delete(id, token);
    final channel = _channel;
    _channel = null;
    _sessionId = null;
    _token = null;
    _connectionId = null;
    try {
      await channel?.sink.close().timeout(
          _policy.duration('session_request_timeout_s', requestTimeout));
    } catch (_) {}
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await endSession();
    await _events.close();
    // Giữ HTTP đang tạo phiên chạy đến phản hồi để thu hồi phiên trả về muộn.
    if (_pendingCreates.isNotEmpty) {
      unawaited(Future.wait(_pendingCreates.toList())
          .then<void>((_) {}, onError: (Object _) {})
          .whenComplete(_client.close));
    } else {
      _client.close();
    }
  }
}
