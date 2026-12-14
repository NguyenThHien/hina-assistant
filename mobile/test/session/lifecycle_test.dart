import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/camera/service.dart';
import 'package:hina_mobile/modules/network/connectivity.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/network/manager.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/modules/voice/activation.dart';

import '../support/fakes.dart';

class ReadinessNetwork extends FakeNetwork {
  bool ready = true;
  int readinessChecks = 0;
  int activations = 0;
  @override
  Future<Map<String, dynamic>> checkReadiness(
      {bool safetyEnabled = true}) async {
    readinessChecks++;
    return {
      'ready': ready,
      'accepting_sessions': ready,
      'safety_available': false
    };
  }

  @override
  Future<void> activate(image, audio,
      {DateTime? capturedAt, refreshInputs}) async {
    activations++;
  }
}

class OfflineConnectivity implements DeviceConnectivity {
  @override
  Stream<bool> get changes => const Stream.empty();
  @override
  Future<bool?> check() async => false;
}

class _WakeSource implements VoiceActivation {
  final wakes = StreamController<void>.broadcast();
  @override
  Stream<void> get onWake => wakes.stream;
  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
}

class _FreshFrameCamera extends FakeCamera implements CameraFrameSource {
  var captures = 0;
  var timestamp = DateTime.now();
  @override
  DateTime? get capturedAt => timestamp;
  @override
  Future<Uint8List?> capture() async {
    if (++captures >= 3) {
      timestamp = DateTime.now();
      return Uint8List.fromList([8]);
    }
    return Uint8List.fromList([9]);
  }
}

class _ValidationRetryNetwork extends ReadinessNetwork {
  final validated = Completer<void>();
  int? firstImage;
  int? secondImage;
  @override
  Future<void> activate(image, audio,
      {DateTime? capturedAt,
      Future<SessionValidationInputs> Function()? refreshInputs}) async {
    firstImage = image.first;
    secondImage = (await refreshInputs!()).image.first;
    validated.complete();
  }
}

void main() {
  test('không có Internet thì không gửi kiểm tra đến Server', () async {
    final transport = ReadinessNetwork();
    final app = SessionController(
        network: transport,
        camera: FakeCamera(),
        capture: FakeCapture(),
        playback: FakePlayback(),
        permissions:
            FakePermissions(PermissionResult.granted, PermissionResult.granted),
        connectivity: OfflineConnectivity());
    addTearDown(app.dispose);
    await app.start();
    expect(transport.readinessChecks, 0);
    expect(transport.connects, 0);
    expect(app.message, contains('Không có kết nối Internet'));
  });
  late ReadinessNetwork network;
  late SessionController controller;
  Future<void> open(
      {FakePlayback? speaker,
      VoiceActivation? voice,
      FakeCamera? camera,
      ReadinessNetwork? transport}) async {
    network = transport ?? ReadinessNetwork();
    controller = SessionController(
        network: network,
        camera: camera ?? FakeCamera(),
        capture: FakeCapture(),
        playback: speaker ?? FakePlayback(),
        voice: voice,
        permissions:
            FakePermissions(PermissionResult.granted, PermissionResult.granted),
        frameInterval: const Duration(hours: 1));
    addTearDown(controller.dispose);
    await controller.start();
  }

  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 25));

  test(
      'thử lại kích hoạt đợi khung camera mới thay vì lấy lại ảnh trong bộ đệm',
      () async {
    final transport = _ValidationRetryNetwork();
    final camera = _FreshFrameCamera();
    await open(camera: camera, transport: transport);
    await controller.startNewSession();
    network.emit(const ConnectedEvent());
    await transport.validated.future.timeout(const Duration(seconds: 2));
    await tick();
    expect(transport.firstImage, 9);
    expect(transport.secondImage, 8);
    expect(controller.phase, SupportSessionPhase.active);
  });

  test('tiếng Hina đang đọc không tự kích hoạt ghi âm và tạo phiên mới',
      () async {
    final voice = _WakeSource();
    addTearDown(voice.wakes.close);
    final speaking = Completer<void>();
    final speaker = FakePlayback()..speechGate = speaking;
    addTearDown(() {
      if (!speaking.isCompleted) speaking.complete();
    });
    await open(speaker: speaker, voice: voice);
    await tick();
    voice.wakes.add(null);
    await tick();
    expect(controller.state, SessionState.ready);
    expect(network.connects, 0);
    speaking.complete();
    await tick();
    voice.wakes.add(null);
    await tick();
    expect(controller.state, SessionState.listening);
    expect(network.connects, 1);
  });

  test('nút ghi âm vẫn ngắt được lời đọc khi người dùng chủ động bấm',
      () async {
    final speaking = Completer<void>();
    final speaker = FakePlayback()..speechGate = speaking;
    addTearDown(() {
      if (!speaking.isCompleted) speaking.complete();
    });
    await open(speaker: speaker);
    await tick();
    await controller.toggleListening();
    expect(controller.state, SessionState.listening);
  });

  test(
      'kiểm tra sẵn sàng không tạo phiên và thiếu Safety không chặn chức năng khác',
      () async {
    await open();
    expect(network.readinessChecks, 1);
    expect(network.connects, 0);
    expect(controller.state, SessionState.ready);
    expect(controller.message, contains('AI an toàn không khả dụng'));
  });

  test('chỉ kích hoạt sau khi camera và socket đã sẵn sàng', () async {
    await open();
    await controller.startNewSession();
    expect(network.activations, 0);
    network.emit(const ConnectedEvent());
    await tick();
    expect(network.activations, 1);
    expect(controller.phase, SupportSessionPhase.active);
  });

  test('mất kết nối giữ phiên và hủy dữ liệu cũ trước khi kết nối lại',
      () async {
    await open();
    await controller.startNewSession();
    network.emit(const ConnectedEvent());
    await tick();
    await controller.toggleListening();
    await controller.toggleListening();
    network.emit(const DisconnectedEvent());
    await tick();
    expect(controller.isActive, isTrue);
    expect(controller.phase, SupportSessionPhase.reconnecting);
    expect(network.endSessionCalled, isFalse);
    final sentAudio =
        network.sent.where((item) => item.startsWith('audio:')).length;
    network.emit(const ConnectedEvent());
    await tick();
    expect(network.activations, 2);
    expect(network.sent.where((item) => item.startsWith('audio:')).length,
        sentAudio);
  });

  test('nút kết thúc thu hồi phiên ngay, không chờ xác nhận ASR', () async {
    await open();
    await controller.startNewSession();
    network.emit(const ConnectedEvent());
    await tick();
    await controller.requestEndSession();
    expect(network.endSessionCalled, isTrue);
    expect(controller.isActive, isFalse);
    expect(controller.confirmationRequired, isFalse);
  });
}
