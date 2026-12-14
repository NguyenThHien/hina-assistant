import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/network/connectivity.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/modules/session/messages.dart';
import 'package:hina_mobile/modules/voice/activation.dart';
import 'package:hina_mobile/modules/voice/playback.dart';
import 'package:hina_mobile/shared/device/probe.dart';

import '../support/fakes.dart';

const _unclear = speechUnclearMessage;

class _Voice implements VoiceActivation, DeviceProbe {
  final wakes = StreamController<void>.broadcast();
  int checks = 0;
  @override
  Stream<void> get onWake => wakes.stream;
  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> check() async => checks++;
}

class _EchoVoice extends _Voice implements UtteranceActivation {
  final mutes = <bool>[];
  @override
  Stream<void> get onSilence => const Stream.empty();
  @override
  void mute(bool muted) => mutes.add(muted);
}

class _CuePlayback extends FakePlayback implements CuePlayback {
  final cues = <Cue>[];
  @override
  Future<void> playCue(Cue cue) async => cues.add(cue);
}

class _Connectivity implements DeviceConnectivity {
  final updates = StreamController<bool>.broadcast();
  bool online = true;
  @override
  Stream<bool> get changes => updates.stream;
  @override
  Future<bool?> check() async => online;
}

/// Ngưỡng ngắn để test không phải chờ theo thời gian thật.
class _FastNetwork extends FakeNetwork {
  @override
  Future<Map<String, dynamic>> checkReadiness(
          {bool safetyEnabled = true}) async =>
      {
        'ready': true,
        'accepting_sessions': true,
        'safety_available': true,
        'client_policy': {
          'readiness_poll_interval_s': 0.02,
          'internet_loss_grace_s': 0.01,
          'network_reminder_interval_s': 0.02,
          'weak_network_after_s': 0.02,
        },
      };
}

Future<void> tick([int ms = 20]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late _FastNetwork network;
  late FakePlayback playback;
  late FakeCapture capture;
  late FakePermissions permissions;
  late _Voice voice;
  late _Connectivity connectivity;
  late SessionController c;

  SessionController build(
      {PermissionResult check = PermissionResult.granted,
      PermissionResult request = PermissionResult.granted,
      _Voice? detector,
      FakePlayback? speaker,
      Duration frameInterval = const Duration(hours: 1)}) {
    network = _FastNetwork();
    playback = speaker ?? FakePlayback();
    capture = FakeCapture();
    permissions = FakePermissions(check, request);
    voice = detector ?? _Voice();
    connectivity = _Connectivity();
    final controller = SessionController(
        network: network,
        camera: FakeCamera(),
        capture: capture,
        playback: playback,
        permissions: permissions,
        voice: voice,
        connectivity: connectivity,
        frameInterval: frameInterval,
        stillWorkingAfter: const Duration(milliseconds: 80),
        safetyStatusSettle: const Duration(milliseconds: 40));
    addTearDown(controller.dispose);
    addTearDown(voice.wakes.close);
    addTearDown(connectivity.updates.close);
    return controller;
  }

  Future<void> openSession() async {
    c = build();
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await tick();
  }

  Future<void> speakRequest() async {
    voice.wakes.add(null);
    await tick();
    await c.toggleListening();
    await tick();
  }

  Future<void> failRequest(int id) async {
    network.emit(
        ErrorEvent(requestId: id, code: 'ASR_EMPTY_RESULT', message: 'x'));
    await tick();
  }

  test('nghe không rõ thì quay về chờ giọng nói, không tự thu vô hạn',
      () async {
    await openSession();
    await speakRequest();
    await failRequest(1);
    expect(playback.spoken.last, _unclear);
    expect(c.state, SessionState.ready);
    expect(capture.starts, 1);
    voice.wakes.add(null);
    await tick();
    expect(c.state, SessionState.listening);
  });

  test('tiếng ồn kích hoạt liên tiếp thì chỉ báo chưa nghe rõ một lần',
      () async {
    await openSession();
    await speakRequest();
    await failRequest(1);
    await speakRequest();
    await failRequest(2);
    expect(playback.spoken.where((s) => s == _unclear), hasLength(1));
    expect(c.state, SessionState.ready);
  });

  test('không đọc câu đã bắt đầu phiên đè lên lúc người dùng đang nói',
      () async {
    c = build();
    await c.start();
    voice.wakes.add(null);
    await tick();
    network.emit(const ConnectedEvent());
    await tick();
    expect(c.state, SessionState.listening);
    expect(playback.spoken, isNot(contains(sessionStartedMessage)));
    await c.toggleListening();
    await tick();
    expect(playback.spoken, contains(sessionStartedMessage));
  });

  test('không kiểm tra micro khi Hina đang đọc', () async {
    await openSession();
    final speech = playback.speechGate = Completer<void>();
    network.emit(const SafetyStatusEvent(false, 'đang đọc dài', code: 'X'));
    await tick();
    final before = voice.checks;
    await tick(80);
    expect(voice.checks, before);
    speech.complete();
  });

  test('đã tắt cảnh báo thì không đọc trạng thái cảnh báo', () async {
    await openSession();
    c.safetyEnabled = false;
    network
        .emit(const SafetyStatusEvent(false, 'cảnh báo gián đoạn', code: 'X'));
    await tick();
    expect(playback.spoken, isNot(contains('cảnh báo gián đoạn')));
  });

  test('mất máy chủ chỉ báo một lần, mất Internet thì nhắc lại', () async {
    await openSession();
    network.emit(const DisconnectedEvent());
    await tick(90);
    expect(playback.spoken.where((s) => s == sessionReconnectingMessage),
        hasLength(1));

    await openSession();
    connectivity.updates.add(false);
    await tick(90);
    expect(playback.spoken.where((s) => s == sessionInternetLostMessage).length,
        greaterThan(1));
  });

  test('mất điều kiện khi đang sẵn sàng đọc đúng nguyên nhân rồi báo trở lại',
      () async {
    c = build();
    await c.start();
    connectivity.online = false;
    await tick(60);
    expect(c.message, 'Mất kết nối Internet. Hina tạm thời chưa sẵn sàng.');
    connectivity.online = true;
    await tick(60);
    expect(c.message, sessionReadyAgainMessage);
    expect(playback.spoken.where((s) => s == sessionReadyAgainMessage),
        hasLength(1));
  });

  test('mở app thiếu quyền thì đọc lý do rồi mở hộp thoại cấp quyền', () async {
    c = build(check: PermissionResult.denied);
    await c.start(askIfMissing: true);
    await tick();
    expect(playback.spoken.first,
        'Vui lòng cấp quyền truy cập camera và micro để sử dụng Hina.');
    expect(c.state, SessionState.ready);
  });

  test('thử lại khi đang mở phiên không bị coi là mất kết nối', () async {
    c = build();
    await c.start();
    await c.startNewSession();
    network.emit(
        const ReconnectingEvent('Hina đang thử kết nối lại. Vui lòng chờ.'));
    await tick();
    expect(c.phase, SupportSessionPhase.starting);
    network.emit(const ConnectedEvent());
    await tick();
    expect(
        playback.spoken, contains('Hina đang thử kết nối lại. Vui lòng chờ.'));
    expect(playback.spoken, contains(sessionStartedMessage));
    expect(playback.spoken, isNot(contains(sessionRestoredMessage)));
  });

  SessionStatusEvent status({required bool safety, double delayMs = 0}) =>
      SessionStatusEvent(
          state: 'ACTIVE',
          safetyAvailable: safety,
          safetyEnabled: true,
          frameDelayMs: delayMs);

  test('server đã báo lý do thì không đọc thêm câu cảnh báo chung', () async {
    await openSession();
    network.emit(status(safety: false));
    network.emit(const SafetyStatusEvent(false, 'Camera đang bị che khuất.',
        code: 'SAFETY_LOW_IMAGE_QUALITY'));
    await tick(80);
    expect(playback.spoken, contains('Camera đang bị che khuất.'));
    expect(playback.spoken, isNot(contains(sessionSafetyUnavailableMessage)));
  });

  test('chỉ có nhịp kiểm tra báo mất cảnh báo thì vẫn đọc một lần', () async {
    await openSession();
    network.emit(status(safety: false));
    network.emit(status(safety: false));
    await tick(80);
    expect(playback.spoken.where((s) => s == sessionSafetyUnavailableMessage),
        hasLength(1));
  });

  test('mạng yếu rồi ổn định thì bật lại trong im lặng', () async {
    await openSession();
    network.emit(status(safety: true, delayMs: 900));
    await tick(40);
    network.emit(status(safety: true, delayMs: 900));
    await tick();
    expect(playback.spoken, contains(sessionWeakNetworkMessage));
    network.emit(status(safety: false, delayMs: 900));
    await tick(80);
    expect(playback.spoken, isNot(contains(sessionSafetyUnavailableMessage)));
    network.emit(status(safety: true));
    await tick();
    expect(network.controls,
        contains(equals({'type': 'SAFETY_ENABLED', 'enabled': true})));
  });

  test('cảnh báo chập chờn thì mỗi phiên chỉ nhắc gián đoạn một lần', () async {
    await openSession();
    for (var i = 0; i < 3; i++) {
      network.emit(const SafetyStatusEvent(false, 'Camera gián đoạn.',
          code: 'SAFETY_IMAGE_UNAVAILABLE'));
      network.emit(const SafetyStatusEvent(true, 'Đã hoạt động lại.',
          code: 'SAFETY_RESTORED'));
      await tick();
    }
    expect(
        playback.spoken.where((s) => s == 'Camera gián đoạn.'), hasLength(1));
    expect(playback.spoken, isNot(contains('Đã hoạt động lại.')));
  });

  test('cảnh báo đang tắt thì chỉ báo lúc mở phiên, không hỏi thêm', () async {
    c = build();
    c.safetyEnabled = false;
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await tick(60);
    expect(playback.spoken, contains(sessionSafetyDisabledMessage));
    expect(playback.spoken.where((s) => s.contains('Có hoặc Không')), isEmpty);
  });

  test('cảnh báo tắt vẫn gửi ảnh mới trong lúc chờ kết quả', () async {
    c = build(frameInterval: const Duration(milliseconds: 10));
    c.safetyEnabled = false;
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await tick(60);
    int images() => network.sent.where((s) => s.startsWith('image:')).length;
    final idle = images();
    await tick(60);
    expect(images(), idle, reason: 'không gửi ảnh khi không có yêu cầu');
    await speakRequest();
    final asked = images();
    await tick(60);
    expect(images(), greaterThan(asked + 1));
  });

  test('có tiếng báo lúc bắt đầu ghi và lúc gửi', () async {
    final speaker = _CuePlayback();
    c = build(speaker: speaker);
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await tick();
    expect(speaker.cues, isEmpty, reason: 'mở phiên không phải là ghi âm');
    await c.toggleListening();
    await tick();
    expect(speaker.cues, [Cue.listening]);
    await c.toggleListening();
    await tick();
    expect(speaker.cues, [Cue.listening, Cue.sent]);
  });

  test('gửi xong báo đang xử lý, chờ lâu thì nhắc vẫn đang xử lý', () async {
    await openSession();
    await speakRequest();
    expect(playback.spoken.last, sessionProcessingMessage);
    await tick(150);
    expect(playback.spoken.where((s) => s == sessionStillWorkingMessage),
        hasLength(1));
  });

  test('có kết quả sớm thì không nói là vẫn đang xử lý', () async {
    await openSession();
    await speakRequest();
    await failRequest(1);
    await tick(150);
    expect(playback.spoken, isNot(contains(sessionStillWorkingMessage)));
  });

  test('tắt micro trong lúc Hina đọc rồi mở lại', () async {
    final detector = _EchoVoice();
    c = build(detector: detector);
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await tick();
    expect(detector.mutes, containsAllInOrder([true, false]));
    expect(detector.mutes.last, isFalse);
  });

  test('mất kết nối lúc mạng yếu vẫn bật lại cảnh báo khi mạng ổn định',
      () async {
    await openSession();
    network.emit(status(safety: true, delayMs: 900));
    await tick(40);
    network.emit(status(safety: true, delayMs: 900));
    await tick();
    network.emit(const ReconnectingEvent('Đang kết nối lại.'));
    await tick();
    network.emit(const ConnectedEvent());
    await tick();
    network.controls.clear();
    network.emit(status(safety: false));
    await tick();
    expect(network.controls,
        contains(equals({'type': 'SAFETY_ENABLED', 'enabled': true})));
  });
}
