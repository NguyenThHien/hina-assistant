import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/network/client.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/network/failure.dart';
import 'package:hina_mobile/modules/network/protocol.dart';

void main() {
  late HttpServer server;
  late int posts;
  var deletes = 0;
  var acknowledge = true;
  var postFailures = 0;
  var activationFailures = 0;
  String? activationMessage;
  int? serverTimeMs;
  var statusQueries = 0;
  var statusState = 'WAITING_ACTIVATION';
  var acknowledgeActivation = true;
  var readinessFailures = 0;
  var readinessCalls = 0;
  final payloads = <Map<String, dynamic>>[];
  final sockets = <WebSocket>[];
  var toSend = <Object>[];
  final received = <Object>[];
  Completer<void>? postGate;
  Completer<void>? firstPing;
  late Completer<void> socketClosed;

  setUp(() async {
    posts = 0;
    deletes = 0;
    acknowledge = true;
    postFailures = 0;
    activationFailures = 0;
    activationMessage = null;
    serverTimeMs = null;
    statusQueries = 0;
    statusState = 'WAITING_ACTIVATION';
    acknowledgeActivation = true;
    readinessFailures = 0;
    readinessCalls = 0;
    payloads.clear();
    sockets.clear();
    toSend = [];
    received.clear();
    postGate = null;
    firstPing = null;
    socketClosed = Completer<void>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      try {
        if (req.uri.path == '/readiness') {
          readinessCalls++;
          req.response.statusCode = readinessFailures-- > 0 ? 500 : 200;
          req.response.write(jsonEncode({
            'ready': true,
            'accepting_sessions': true,
            'safety_available': false,
            'client_policy': {'max_audio_seconds': 15}
          }));
          await req.response.close();
        } else if (req.method == 'POST' && req.uri.path == '/sessions') {
          posts++;
          payloads.add(jsonDecode(await utf8.decoder.bind(req).join())
              as Map<String, dynamic>);
          await postGate?.future;
          if (postFailures-- > 0) {
            req.response.statusCode = 500;
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = 201
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'session_id': 's$posts', 'token': 't'}));
          await req.response.close();
        } else if (req.method == 'DELETE') {
          expect(req.headers.value('Authorization'), 'Bearer t');
          deletes++;
          req.response.statusCode = 204;
          await req.response.close();
        } else if (req.method == 'GET' &&
            req.uri.path.startsWith('/sessions/')) {
          statusQueries++;
          req.response.write(jsonEncode({
            'state': statusState,
            'connection_id': 'c${sockets.length}',
            'safety_enabled': true,
            'safety_available': true
          }));
          await req.response.close();
        } else if (req.uri.path == '/ws' &&
            WebSocketTransformer.isUpgradeRequest(req)) {
          final socket = await WebSocketTransformer.upgrade(req);
          sockets.add(socket);
          final connectionId = 'c${sockets.length}';
          if (acknowledge) {
            socket.add(jsonEncode({
              'type': 'SESSION_CONNECTED',
              'server_time_ms': serverTimeMs,
              'connection_id': connectionId,
              'state': 'WAITING_ACTIVATION'
            }));
          }
          socket.listen((dynamic message) {
            if (message != null) received.add(message as Object);
            if (message is String &&
                jsonDecode(message)['type'] == 'ping' &&
                firstPing?.isCompleted == false) {
              firstPing!.complete();
            }
            if (message is String &&
                jsonDecode(message)['type'] == 'SESSION_READY') {
              if (activationFailures-- > 0) {
                socket.add(jsonEncode({
                  'type': 'SESSION_TEST_FAILED',
                  'message': activationMessage,
                  'connection_id': connectionId
                }));
              } else if (acknowledgeActivation) {
                statusState = 'ACTIVE';
                socket.add(jsonEncode({
                  'type': 'SESSION_ACTIVE',
                  'state': 'ACTIVE',
                  'connection_id': connectionId,
                  'safety_enabled': true,
                  'safety_available': true
                }));
              }
            }
          }, onDone: () {
            if (!socketClosed.isCompleted) socketClosed.complete();
            unawaited(socket.close());
          });
          toSend.forEach(socket.add);
        } else {
          req.response.statusCode = 404;
          await req.response.close();
        }
      } on Exception {
        // kết nối thử nghiệm: lỗi đóng socket không ảnh hưởng assertion
      }
    });
  });

  tearDown(() => server.close(force: true));

  test('readiness retries twice and exposes safety availability and policy',
      () async {
    readinessFailures = 2;
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        retryDelay: Duration.zero);
    addTearDown(network.close);
    final status = await network.checkReadiness(safetyEnabled: false);
    expect(readinessCalls, 3);
    expect(status['safety_available'], isFalse);
    expect(status['client_policy']['max_audio_seconds'], 15);
  });

  test('server errors are bounded and never described as device offline',
      () async {
    readinessFailures = 10;
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        retryDelay: Duration.zero);
    addTearDown(network.close);
    await expectLater(
        network.checkReadiness(),
        throwsA(isA<NetworkFailure>()
            .having((e) => e.code, 'code', 'SERVER_ERROR')));
    expect(readinessCalls, 3);
  });

  test('create retries reuse request id and safety configuration', () async {
    postFailures = 2;
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        retryDelay: Duration.zero);
    addTearDown(network.close);
    network.configureSession(safetyEnabled: false);
    await network.connect();
    expect(posts, 3);
    expect(payloads.map((p) => p['request_id']).toSet(), hasLength(1));
    expect(
        payloads.every((p) => p['config']['safety_enabled'] == false), isTrue);
    expect(network.isConnected, isTrue);
  });

  test('không tạo được phiên thì báo đúng là không thể bắt đầu', () async {
    final network =
        HttpWsNetworkManager('http://127.0.0.1:1', retryDelay: Duration.zero);
    addTearDown(network.close);
    final events = <ServerEvent>[];
    network.events.listen(events.add);
    await network.connect();
    await Future<void>.delayed(Duration.zero);
    expect(events.whereType<ConnectionFailedEvent>().single.message,
        'Không thể bắt đầu phiên hỗ trợ. Vui lòng thử lại.');
  });

  test('tạo được phiên nhưng không mở được kết nối thì nêu đúng giai đoạn',
      () async {
    acknowledge = false;
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        requestTimeout: const Duration(milliseconds: 40),
        reconnectDelays: const []);
    addTearDown(network.close);
    final events = <ServerEvent>[];
    network.events.listen(events.add);
    await network.connect();
    await Future<void>.delayed(Duration.zero);
    expect(events.whereType<ConnectionFailedEvent>().single.message,
        'Không thể kết nối với máy chủ. Phiên hỗ trợ không thể bắt đầu.');
  });

  test('transport is not connected until SESSION_CONNECTED arrives', () async {
    acknowledge = false;
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        requestTimeout: const Duration(milliseconds: 40),
        reconnectDelays: const []);
    addTearDown(network.close);
    final events = <ServerEvent>[];
    network.events.listen(events.add);
    await network.connect();
    await Future<void>.delayed(Duration.zero);
    expect(network.isConnected, isFalse);
    expect(events.whereType<ConnectedEvent>(), isEmpty);
    expect(events.whereType<ConnectionFailedEvent>(), hasLength(1));
  });

  test('activation sends image first and retries failed validation twice',
      () async {
    activationFailures = 2;
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
    addTearDown(network.close);
    await network.connect();
    await network.activate(Uint8List.fromList([9]), Uint8List.fromList([1, 2]));
    expect(received, hasLength(6));
    for (var index = 0; index < 6; index += 2) {
      expect(decodeFrame(Uint8List.fromList(received[index] as List<int>)).kind,
          Kind.timedImage);
      final ready = jsonDecode(received[index + 1] as String);
      expect(ready['connection_id'], 'c1');
      expect(ready['audio'], base64Encode([1, 2]));
    }
  });

  for (final offset in [-72000, 72000]) {
    test('quy đổi thời gian ảnh khi hai đồng hồ lệch $offset ms, giữ tuổi ảnh',
        () async {
      serverTimeMs = DateTime.now().millisecondsSinceEpoch + offset;
      final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
      addTearDown(network.close);
      await network.connect();
      final now = DateTime.now();
      network.sendImage(1, Uint8List.fromList([9]), capturedAt: now);
      network.sendImage(2, Uint8List.fromList([8]),
          capturedAt: now.subtract(const Duration(seconds: 3)));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final frames = received
          .whereType<List<int>>()
          .map((data) => decodeFrame(Uint8List.fromList(data)))
          .toList();
      final fresh =
          ByteData.sublistView(frames[0].payload).getUint64(0, Endian.big);
      final stale =
          ByteData.sublistView(frames[1].payload).getUint64(0, Endian.big);
      expect(fresh, closeTo(serverTimeMs!, 200));
      expect(fresh - stale, closeTo(3000, 50));
    });
  }

  test('kiểm tra đầu vào thất bại phải lấy lại ảnh và âm thanh mới', () async {
    activationFailures = 1;
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
    addTearDown(network.close);
    await network.connect();
    var refreshes = 0;
    await network.activate(Uint8List.fromList([9]), Uint8List.fromList([1, 2]),
        refreshInputs: () async {
      refreshes++;
      return (
        image: Uint8List.fromList([8]),
        audio: Uint8List.fromList([3, 4]),
        capturedAt: DateTime.now()
      );
    });
    expect(refreshes, 1);
    final images = received
        .whereType<List<int>>()
        .map((data) => decodeFrame(Uint8List.fromList(data)))
        .toList();
    expect(images.first.payload.sublist(8), [9]);
    expect(images.last.payload.sublist(8), [8]);
    final lastReady = jsonDecode(received.last as String);
    expect(lastReady['audio'], base64Encode([3, 4]));
  });

  test('lỗi kích hoạt giữ nguyên lý do server, không suy đoán che camera',
      () async {
    activationFailures = 3;
    activationMessage =
        'Ảnh đến server quá trễ. Vui lòng kiểm tra kết nối và bấm Kiểm tra lại.';
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
    addTearDown(network.close);
    await network.connect();
    await expectLater(
      network.activate(Uint8List.fromList([9]), Uint8List.fromList([1, 2])),
      throwsA(isA<NetworkFailure>()
          .having((error) => error.message, 'message', activationMessage)),
    );
  });

  test('server cũ thiếu lý do trả thông báo trung lập', () async {
    activationFailures = 3;
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
    addTearDown(network.close);
    await network.connect();
    await expectLater(
      network.activate(Uint8List.fromList([9]), Uint8List.fromList([1, 2])),
      throwsA(isA<NetworkFailure>().having((error) => error.message, 'message',
          'Server chưa xác nhận dữ liệu kiểm tra thiết bị. Vui lòng bấm Kiểm tra lại.')),
    );
  });

  test('missing activation ACK queries canonical HTTP state', () async {
    acknowledgeActivation = false;
    statusState = 'ACTIVE';
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        requestTimeout: const Duration(milliseconds: 40));
    addTearDown(network.close);
    await network.connect();
    await network.activate(Uint8List.fromList([9]), Uint8List.fromList([1, 2]));
    expect(statusQueries, 1);
  });

  test('missing pong reconnects same session despite image traffic', () async {
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        heartbeatInterval: const Duration(milliseconds: 10),
        pongTimeout: const Duration(milliseconds: 35),
        reconnectDelays: const [Duration.zero]);
    addTearDown(network.close);
    final events = <ServerEvent>[];
    network.events.listen(events.add);
    await network.connect();
    final images = Timer.periodic(const Duration(milliseconds: 5),
        (_) => network.sendImage(1, Uint8List.fromList([1])));
    addTearDown(images.cancel);
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (sockets.length < 2 && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(sockets, hasLength(2));
    expect(posts, 1);
    expect(events.whereType<DisconnectedEvent>(), hasLength(1));
    expect(events.whereType<ReconnectingEvent>(), isNotEmpty);
  });

  test('mất Internet tạm dừng nối lại, có mạng dùng lại cùng phiên', () async {
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        reconnectDelays: const [Duration.zero]);
    addTearDown(network.close);
    final reconnected = Completer<void>();
    var connections = 0;
    network.events.listen((event) {
      if (event is ConnectedEvent && ++connections == 2) reconnected.complete();
    });
    await network.connect();
    network.updateConnectivity(false);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(network.isConnected, isFalse);
    expect(sockets, hasLength(1));
    network.updateConnectivity(true);
    await reconnected.future.timeout(const Duration(seconds: 2));
    expect(posts, 1);
    expect(sockets, hasLength(2));
  });

  test('kết thúc khi đợi Internet không mở lại socket', () async {
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        reconnectDelays: const [Duration.zero]);
    addTearDown(network.close);
    await network.connect();
    network.updateConnectivity(false);
    await network.endSession();
    network.updateConnectivity(true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(network.isConnected, isFalse);
    expect(sockets, hasLength(1));
    expect(deletes, 1);
  });

  test('disabled safety uses its own slower heartbeat interval', () async {
    firstPing = Completer<void>();
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        heartbeatInterval: const Duration(milliseconds: 5),
        disabledHeartbeatInterval: const Duration(milliseconds: 80));
    addTearDown(network.close);
    network.configureSession(safetyEnabled: false);
    await network.connect();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(received, isEmpty);
    await firstPing!.future.timeout(const Duration(seconds: 2));
    expect(
        received
            .whereType<String>()
            .map(jsonDecode)
            .where((dynamic j) => j['type'] == 'ping'),
        hasLength(1));
  });

  test('reconnection discards buffered TTS and sends no old application data',
      () async {
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        reconnectDelays: const [Duration.zero]);
    addTearDown(network.close);
    final reconnected = Completer<void>();
    final result = Completer<ResultEvent>();
    var connected = 0;
    network.events.listen((event) {
      if (event is ConnectedEvent && ++connected == 2) reconnected.complete();
      if (event is ResultEvent) result.complete(event);
    });
    await network.connect();
    network.sendAudio(4, Uint8List.fromList([1, 2]));
    sockets.first.add(encodeFrame(Kind.tts, 4, Uint8List.fromList([7])));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await sockets.first.close();
    await reconnected.future.timeout(const Duration(seconds: 2));
    sockets.last.add(jsonEncode({
      'type': 'result',
      'request_id': 4,
      'intent': 'READ_TEXT',
      'text': 'a'
    }));
    expect((await result.future).audio, isNull);
    expect(received.whereType<List<int>>(), hasLength(1));
    expect(posts, 1);
  });

  test('hạn dùng được quy về giờ điện thoại dù hai máy lệch nhau', () async {
    const skew = 3600;
    final phone = DateTime.now().millisecondsSinceEpoch;
    serverTimeMs = phone + skew * 1000;
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
    addTearDown(network.close);
    final alert = Completer<AlertEvent>();
    final result = Completer<ResultEvent>();
    network.events.listen((event) {
      if (event is AlertEvent) alert.complete(event);
      if (event is ResultEvent) result.complete(event);
    });
    await network.connect();
    final expiry = serverTimeMs! / 1000 + 4;
    sockets.first.add(jsonEncode({
      'type': 'alert',
      'alert_id': '1',
      'track_id': '1',
      'risk_level': 'HIGH',
      'hazard_type': 'Person',
      'position': 'ahead',
      'alert_text': 'a',
      'expires_at': expiry
    }));
    sockets.first.add(jsonEncode({
      'type': 'result',
      'request_id': 1,
      'intent': 'DESCRIBE_SCENE',
      'text': 'a',
      'expires_at': expiry,
      'parts': [
        {'text': 'a', 'expires_at': expiry}
      ]
    }));
    final wanted = phone / 1000 + 4;
    expect((await alert.future).expiresAt, closeTo(wanted, 1));
    final reply = await result.future;
    expect(reply.expiresAt, closeTo(wanted, 1));
    expect(reply.parts.single['expires_at'], closeTo(wanted, 1));
  });

  test('pong exposes canonical session status', () {
    final event = ServerEvent.fromJson({
      'type': 'pong',
      'state': 'ACTIVE',
      'safety_available': false,
      'safety_enabled': true,
      'connection_id': 'c1',
      'frame_delay_ms': 750
    });
    expect(event, isA<SessionStatusEvent>());
    final status = event! as SessionStatusEvent;
    expect(status.state, 'ACTIVE');
    expect(status.safetyAvailable, isFalse);
    expect(status.safetyEnabled, isTrue);
    expect(status.frameDelayMs, 750);
  });

  test('endSession deletes the authenticated server session', () async {
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
    addTearDown(network.close);
    await network.connect();
    await network.endSession();
    expect(deletes, 1);
  });

  test('JSON heartbeat keeps an active session alive without camera frames',
      () async {
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}',
        heartbeatInterval: const Duration(milliseconds: 20));
    addTearDown(network.close);
    await network.connect();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(
        received
            .whereType<String>()
            .map(jsonDecode)
            .where((dynamic message) => message['type'] == 'ping'),
        isNotEmpty);
    await network.endSession();
    await socketClosed.future.timeout(const Duration(seconds: 2));
    final count = received.length;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(received.length, count);
  });

  test('ending while session creation is pending cannot reopen its socket',
      () async {
    postGate = Completer<void>();
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
    addTearDown(network.close);
    final connecting = network.connect();
    while (posts == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    await network.endSession();
    postGate!.complete();
    await connecting;
    expect(network.isConnected, isFalse);
    expect(posts, 1);
    expect(deletes, 1);
  });

  test('close reclaims a session returned by a pending POST', () async {
    postGate = Completer<void>();
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
    final connecting = network.connect();
    while (posts == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    await network.close();
    postGate!.complete();
    await connecting;
    expect(deletes, 1);
    expect(sockets, isEmpty);
  });

  test('endSession đóng kết nối và không tự kết nối lại', () async {
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
    final events = <ServerEvent>[];
    final sub = network.events.listen(events.add);
    addTearDown(() async {
      await sub.cancel();
      await network.close();
    });

    await network.connect();
    expect(network.isConnected, isTrue);
    expect(posts, 1);

    await network.endSession();
    expect(network.isConnected, isFalse);

    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(posts, 1);
    expect(events.whereType<DisconnectedEvent>(), isEmpty);
  });

  test('connect sau endSession mở phiên mới', () async {
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
    addTearDown(network.close);

    await network.connect();
    await network.endSession();
    await network.connect();

    expect(posts, 2);
    expect(network.isConnected, isTrue);
  });

  test('khung TTS trước result được gắn vào result cùng request_id', () async {
    toSend = [
      encodeFrame(Kind.tts, 4, Uint8List.fromList([7, 7])),
      jsonEncode({
        'type': 'result',
        'request_id': 4,
        'intent': 'READ_TEXT',
        'text': 'a'
      }),
      jsonEncode({
        'type': 'result',
        'request_id': 5,
        'intent': 'READ_TEXT',
        'text': 'b'
      }),
    ];
    final network = HttpWsNetworkManager('http://127.0.0.1:${server.port}');
    addTearDown(network.close);
    final results = <ResultEvent>[];
    final got = Completer<void>();
    network.events.listen((e) {
      if (e is ResultEvent) results.add(e);
      if (results.length == 2 && !got.isCompleted) got.complete();
    });

    await network.connect();
    await got.future.timeout(const Duration(seconds: 5));

    expect(results[0].audio, [7, 7]);
    expect(results[1].audio, isNull);
  });
}
