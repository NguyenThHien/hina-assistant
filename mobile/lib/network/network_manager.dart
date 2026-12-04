import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'package:hina_mobile/core/protocol.dart';
import 'package:hina_mobile/network/server_event.dart';

abstract class NetworkManager {
  Stream<ServerEvent> get events;
  bool get isConnected;

  /// Tạo phiên và mở kết nối một lần; không tự kết nối lại.
  Future<void> connect();

  /// Gửi PCM của lượt nói kèm mã yêu cầu.
  void sendAudio(int requestId, Uint8List pcm);

  /// Gửi JPEG kèm mã khung hoặc mã câu hỏi.
  void sendImage(int frameId, Uint8List jpeg);

  /// Gửi lệnh điều khiển phiên hoặc hủy yêu cầu đang chờ.
  void sendControl(Map<String, Object> message);

  /// Đóng phiên hiện tại; không tự kết nối lại.
  Future<void> endSession();

  /// Đóng kết nối, xóa phiên và giải phóng tài nguyên mạng.
  Future<void> close();
}

class HttpWsNetworkManager implements NetworkManager {
  /// Cấu hình máy chủ, máy khách HTTP và nhịp kiểm tra.
  HttpWsNetworkManager(this.baseUrl,
      {http.Client? client,
      this.heartbeatInterval = const Duration(seconds: 10)})
      : _client = client ?? http.Client();

  final String baseUrl;
  final Duration heartbeatInterval;
  final http.Client _client;
  final _events = StreamController<ServerEvent>.broadcast();

  WebSocketChannel? _channel;
  String? _sessionId;
  String? _token;
  bool _closed = false;
  bool _ended = false;
  int _generation = 0;
  Future<void>? _opening;
  Timer? _heartbeat;
  Frame? _tts;

  @override
  Stream<ServerEvent> get events => _events.stream;

  @override
  bool get isConnected => _channel != null;

  /// Mở kết nối một lần; dùng chung tác vụ đang mở.
  @override
  Future<void> connect() {
    if (_closed || isConnected) return Future<void>.value();
    if (_opening != null) return _opening!;
    _closed = false;
    _ended = false;
    final generation = ++_generation;
    return _opening = _open(generation).whenComplete(() => _opening = null);
  }

  /// Tạo phiên HTTP rồi mở WebSocket nếu lượt kết nối vẫn còn hiệu lực.
  Future<void> _open(int generation) async {
    try {
      final res = await _client
          .post(Uri.parse('$baseUrl/sessions'))
          .timeout(const Duration(seconds: 10));
      if (generation != _generation || _closed || _ended) return;
      if (res.statusCode != 201) {
        throw HttpException('Không tạo được phiên: HTTP ${res.statusCode}');
      }
      final body = jsonDecode(res.body);
      if (body case {'session_id': String sessionId, 'token': String token}) {
        _sessionId = sessionId;
        _token = token;
      } else {
        throw const FormatException('Phản hồi tạo phiên không hợp lệ');
      }

      final base = Uri.parse(baseUrl);
      final wsUrl = base.replace(
          scheme: base.scheme == 'https' ? 'wss' : 'ws', path: '/ws');
      final channel = IOWebSocketChannel.connect(wsUrl,
          headers: {'Authorization': 'Bearer ${_token ?? ''}'},
          pingInterval: const Duration(seconds: 20),
          connectTimeout: const Duration(seconds: 10));
      await channel.ready.timeout(const Duration(seconds: 10));
      if (generation != _generation || _closed || _ended) {
        await channel.sink.close();
        return;
      }

      _channel = channel;
      _heartbeat?.cancel();
      _heartbeat = Timer.periodic(
          heartbeatInterval, (_) => sendControl({'type': 'ping'}));
      _events.add(const ConnectedEvent());
      channel.stream.listen(
        _onMessage,
        onDone: () {
          if (generation == _generation) _onDown();
        },
        onError: (_) {
          if (generation == _generation) _onDown();
        },
        cancelOnError: true,
      );
    } on Exception {
      // Lỗi kết nối đưa ứng dụng về chờ phát hiện giọng nói.
      if (generation == _generation) _onDown();
    }
  }

  /// Đọc sự kiện JSON và ghép âm thanh với kết quả cùng mã.
  void _onMessage(dynamic message) {
    if (message is List<int>) {
      _onBinary(Uint8List.fromList(message));
      return;
    }
    if (message is! String) return;
    try {
      final json = jsonDecode(message);
      if (json is! Map<String, dynamic>) return;
      var event = ServerEvent.fromJson(json);
      if (event is ResultEvent) {
        final tts = _tts;
        _tts = null;
        if (tts != null && tts.requestId == event.requestId) {
          event = event.withAudio(tts.payload);
        }
      }
      if (event != null) _events.add(event);
    } on Exception {
      // message sai định dạng: bỏ qua, không làm rớt kết nối
    }
  }

  /// Server gửi khung TTS ngay trước result cùng request_id: giữ lại để gắn vào result.
  void _onBinary(Uint8List data) {
    try {
      final frame = decodeFrame(data);
      if (frame.kind == Kind.tts) _tts = frame;
    } on ProtocolException {
      // khung hỏng: bỏ qua, result vẫn được đọc bằng TTS của máy
    }
  }

  /// Dừng nhịp kiểm tra và báo mất kết nối nếu phiên chưa đóng.
  void _onDown() {
    _heartbeat?.cancel();
    _channel = null;
    if (_closed || _ended) return;
    _events.add(const DisconnectedEvent());
  }

  /// Gửi PCM của lượt nói kèm mã yêu cầu.
  @override
  void sendAudio(int requestId, Uint8List pcm) =>
      _channel?.sink.add(encodeFrame(Kind.audio, requestId, pcm));

  /// Gửi JPEG kèm mã khung hoặc mã câu hỏi.
  @override
  void sendImage(int frameId, Uint8List jpeg) =>
      _channel?.sink.add(encodeFrame(Kind.image, frameId, jpeg));

  /// Gửi lệnh điều khiển phiên qua kết nối hiện tại.
  @override
  void sendControl(Map<String, Object> message) =>
      _channel?.sink.add(jsonEncode(message));

  /// Đóng kết nối phiên và bỏ dữ liệu đang chờ.
  @override
  Future<void> endSession() async {
    _heartbeat?.cancel();
    _ended = true;
    _generation++;
    _opening = null;
    _tts = null;
    final channel = _channel;
    _channel = null;
    await channel?.sink.close();
    _sessionId = null;
    _token = null;
  }

  /// Đóng kết nối, xóa phiên và giải phóng tài nguyên mạng.
  @override
  Future<void> close() async {
    _heartbeat?.cancel();
    _closed = true;
    _generation++;
    final channel = _channel;
    _channel = null;
    await channel?.sink.close();
    if (_sessionId != null && _token != null) {
      try {
        await _client.delete(
          Uri.parse('$baseUrl/sessions/$_sessionId'),
          headers: {'Authorization': 'Bearer $_token'},
        ).timeout(const Duration(seconds: 3));
      } on Exception {
        // Không xóa được phiên thì chờ mã xác thực tự hết hạn.
      }
    }
    await _events.close();
    _client.close();
  }
}
