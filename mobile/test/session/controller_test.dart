import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/modules/session/messages.dart';
import 'package:hina_mobile/modules/voice/playback.dart';

import '../support/fakes.dart';

Future<void> settle([int ms = 20]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late FakeNetwork network;
  late FakePlayback playback;
  late FakePermissions perms;

  SessionController build({
    PermissionResult check = PermissionResult.granted,
    PermissionResult request = PermissionResult.granted,
    Duration requestTimeout = const Duration(seconds: 20),
    Duration alertCooldown = const Duration(seconds: 3),
    Duration maxListen = const Duration(seconds: 8),
    Duration audioReceiptTimeout = const Duration(seconds: 2),
    Duration ttsFallbackTimeout = const Duration(seconds: 3),
  }) {
    network = FakeNetwork();
    playback = FakePlayback();
    return SessionController(
      network: network,
      camera: FakeCamera(),
      capture: FakeCapture(),
      playback: playback,
      permissions: perms = FakePermissions(check, request),
      requestTimeout: requestTimeout,
      audioReceiptTimeout: audioReceiptTimeout,
      ttsFallbackTimeout: ttsFallbackTimeout,
      maxListen: maxListen,
      alertCooldown: alertCooldown,
      dangerRepeatGap: const Duration(milliseconds: 1),
      frameInterval:
          const Duration(hours: 1), // tắt vòng gửi frame định kỳ trong test
    );
  }

  Future<SessionController> started({
    Duration requestTimeout = const Duration(seconds: 20),
    Duration alertCooldown = const Duration(seconds: 3),
    Duration maxListen = const Duration(seconds: 8),
  }) async {
    final c = build(
        requestTimeout: requestTimeout,
        alertCooldown: alertCooldown,
        maxListen: maxListen);
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await settle();
    return c;
  }

  Future<void> ask(SessionController c) async {
    await c.toggleListening(); // bắt đầu nghe
    await c.toggleListening(); // gửi
  }

  test('turning alerts on sends a fresh image before the server checks',
      () async {
    final c = await started();
    addTearDown(c.dispose);
    c.safetyEnabled = false;
    await settle();
    network.sent.clear();
    c.safetyEnabled = true;
    await settle();
    final image = network.sent.indexWhere((s) => s.startsWith('image:'));
    final enable = network.sent.indexWhere((s) => s.contains('SAFETY_ENABLED'));
    expect(image, isNonNegative);
    expect(enable, greaterThan(image));
  });
  test('missing fallback reply eventually reads original once', () async {
    final c = build(ttsFallbackTimeout: const Duration(milliseconds: 10));
    addTearDown(c.dispose);
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await settle();
    await ask(c);
    playback.playError = Exception('decode');
    network.emit(ResultEvent(
        requestId: 1,
        intent: 'READ_TEXT',
        text: 'original',
        audio: Uint8List(1)));
    await Future.doWhile(() async {
      await settle(1);
      return !playback.spoken.contains('original');
    }).timeout(const Duration(seconds: 2));
    network.emit(const TtsFallbackEvent(1, 'too late', 'fallback'));
    await settle();
    expect(playback.spoken.where((s) => s == 'original'), hasLength(1));
    expect(playback.spoken, isNot(contains('too late')));
  });
  test('output failure preserves answer and never asks for decode fallback',
      () async {
    final c = await started();
    addTearDown(c.dispose);
    await ask(c);
    playback.playError = const AudioOutputException('device');
    network.emit(ResultEvent(
        requestId: 1,
        intent: 'READ_TEXT',
        text: 'original',
        audio: Uint8List(1)));
    await settle();
    expect(c.message, contains('original'));
    expect(c.speechFailed, isTrue);
    expect(playback.failureClips, 0);
    expect(
        network.sent.where((s) => s.contains('AUDIO_DECODE_ERROR')), isEmpty);
  });
  test('local TTS failure keeps original and plays prerecorded message once',
      () async {
    final c = await started();
    addTearDown(c.dispose);
    await ask(c);
    playback.speakError = StateError('tts');
    network.emit(
        const ResultEvent(requestId: 1, intent: 'READ_TEXT', text: 'original'));
    await settle();
    expect(c.message, contains('original'));
    expect(c.speechFailed, isTrue);
    expect(playback.failureClips, 1);
  });
  test('pause cancels pending fallback without reading stale text', () async {
    final c = await started();
    addTearDown(c.dispose);
    await ask(c);
    playback.playError = Exception('decode');
    network.emit(ResultEvent(
        requestId: 1,
        intent: 'READ_TEXT',
        text: 'original',
        audio: Uint8List(1)));
    await settle();
    await c.pause();
    network.emit(const TtsFallbackEvent(1, 'late', 'fallback'));
    await settle();
    expect(playback.spoken, isNot(contains('original')));
    expect(playback.spoken, isNot(contains('late')));
  });
  test('decode error requests server text and ignores unrelated fallback',
      () async {
    final c = await started();
    addTearDown(c.dispose);
    await ask(c);
    playback.playError = Exception('decode');
    network.emit(ResultEvent(
        requestId: 1,
        intent: 'READ_TEXT',
        text: 'original',
        audio: Uint8List(1)));
    await settle();
    expect(network.sent,
        contains('control:{type: AUDIO_DECODE_ERROR, request_id: 1}'));
    expect(playback.spoken, isNot(contains('original')));
    network.emit(const TtsFallbackEvent(99, 'wrong', 'fallback'));
    network.emit(const TtsFallbackEvent(1, 'server text', 'fallback'));
    await settle();
    expect(playback.spoken, contains('server text'));
    expect(playback.spoken, isNot(contains('wrong')));
  });
  test('initial fallback is spoken exactly once with result', () async {
    final c = await started();
    addTearDown(c.dispose);
    await ask(c);
    network.emit(const TtsFallbackEvent(1, 'original', 'fallback'));
    network.emit(
        const ResultEvent(requestId: 1, intent: 'READ_TEXT', text: 'original'));
    network.emit(const TtsFallbackEvent(1, 'late', 'fallback'));
    await settle();
    expect(playback.spoken.where((s) => s == 'original'), hasLength(1));
    expect(playback.spoken, isNot(contains('late')));
  });
  test('missing matching ACK cancels request, speaks then waits for speech',
      () async {
    final c = build(audioReceiptTimeout: const Duration(milliseconds: 20));
    addTearDown(c.dispose);
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await settle();
    await ask(c);
    network.emit(const AudioReceivedEvent(99));
    await settle(60);
    expect(network.sent, contains('control:{type: cancel, request_id: 1}'));
    expect(playback.spoken, contains(requestNotSentMessage));
    expect(c.state, SessionState.ready);
    network.emit(const AudioReceivedEvent(1));
    network.emit(
        const ResultEvent(requestId: 1, intent: 'READ_TEXT', text: 'late'));
    await settle();
    expect(playback.spoken, isNot(contains('late')));
  });

  test('matching ACK stops receipt deadline while result remains pending',
      () async {
    final c = build(audioReceiptTimeout: const Duration(milliseconds: 30));
    addTearDown(c.dispose);
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await settle();
    await ask(c);
    network.emit(const AudioReceivedEvent(1));
    await settle(60);
    expect(c.state, SessionState.processing);
    expect(network.sent.where((s) => s.contains('cancel')), isEmpty);
  });

  test('STT error waits for speech before accepting a new turn', () async {
    final c = await started();
    addTearDown(c.dispose);
    await ask(c);
    await settle();
    final gate = playback.speechGate = Completer<void>();
    network.emit(const ErrorEvent(
        requestId: 1, code: 'ASR_LOW_CONFIDENCE', message: 'wrong text'));
    await settle();
    expect(c.state, SessionState.speaking);
    expect((c.capture as FakeCapture).starts, 1);
    expect(playback.spoken.last, speechUnclearMessage);
    gate.complete();
    await settle();
    expect(c.state, SessionState.ready);
    expect((c.capture as FakeCapture).starts, 1);
  });

  test('disconnect cancels receipt deadline and does not restart recording',
      () async {
    final c = build(audioReceiptTimeout: const Duration(milliseconds: 30));
    addTearDown(c.dispose);
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await settle();
    await ask(c);
    network.emit(const DisconnectedEvent());
    await settle(70);
    expect(c.state, SessionState.disconnected);
    expect(playback.spoken, isNot(contains(requestNotSentMessage)));
  });

  test('requesting end during STT error speech cancels automatic recording',
      () async {
    final c = await started();
    addTearDown(c.dispose);
    await ask(c);
    await settle();
    final gate = playback.speechGate = Completer<void>();
    network.emit(const ErrorEvent(
        requestId: 1, code: 'INVALID_AUDIO', message: 'error'));
    await settle();
    await c.requestEndSession();
    gate.complete();
    await settle();
    expect((c.capture as FakeCapture).starts, 1);
    expect(network.endSessionCalled, isTrue);
  });

  test('goes ready and announces when connected', () async {
    final c = await started();
    addTearDown(c.dispose);
    expect(c.state, SessionState.ready);
    expect(playback.spoken, [
      sessionReadyMessage,
      sessionStartingMessage,
      sessionStartedMessage,
    ]);
  });

  test('foreground boot stays idle without camera or network session',
      () async {
    final c = build();
    addTearDown(c.dispose);
    await c.start();
    expect(network.connects, 0);
    expect(c.state, SessionState.ready);
    expect((c.camera as FakeCamera).starts, 0);
  });

  test(
      'speech records before connecting and buffers until the connection arrives',
      () async {
    final c = build();
    addTearDown(c.dispose);
    await c.start();
    await c.toggleListening();
    expect((c.capture as FakeCapture).starts, 1);
    expect(c.state, SessionState.listening);
    expect(network.isConnected, isFalse);
    await c.toggleListening();
    expect(c.state, SessionState.processing);
    expect(network.sent, isEmpty);
    network.emit(const ConnectedEvent());
    await settle();
    expect(network.sent.where((event) => !event.startsWith('control:')),
        ['image:1', 'audio:1']);
  });

  test('background clears active capture and ignores late result after resume',
      () async {
    final c = await started();
    addTearDown(c.dispose);
    await ask(c);
    await c.pause();
    expect(c.isActive, isFalse);
    expect((c.camera as FakeCamera).stops, greaterThan(0));
    await c.resume();
    network.emit(
        const ResultEvent(requestId: 1, intent: 'READ_TEXT', text: 'late'));
    await settle();
    expect(c.state, SessionState.ended);
    expect(playback.spoken, isNot(contains('late')));
    expect(network.connects, 1);
  });

  test('recording stop failure recovers to allow another turn', () async {
    final c = await started();
    addTearDown(c.dispose);
    await c.toggleListening();
    (c.capture as FakeCapture).stopError = Exception('microphone stopped');
    await c.toggleListening();
    expect(c.state, SessionState.ready);
    expect(network.sent.where((m) => m.startsWith('audio')), isEmpty);
    await ask(c);
    expect(network.sent, contains('audio:2'));
  });

  test('cleanup failure still closes network and allows a later session',
      () async {
    final c = await started();
    addTearDown(c.dispose);
    (c.capture as FakeCapture).stopError = Exception('already stopped');
    network.emit(const ResultEvent(
        requestId: 0, intent: 'END_SESSION', text: 'Tạm biệt'));
    await settle();
    expect(c.isActive, isFalse);
    expect(network.endSessionCalled, isTrue);
    expect((c.camera as FakeCamera).stops, greaterThan(0));
    await c.startNewSession();
    expect(network.connects, 2);
  });

  test('explains and waits for a tap before asking for permissions, then boots',
      () async {
    final c = build(check: PermissionResult.denied);
    addTearDown(c.dispose);

    await c.start();
    await settle();
    expect(c.state, SessionState.needsPermission);
    expect(playback.spoken.single, contains('camera'));

    await c
        .toggleListening(); // người dùng bấm -> hiện popup hệ thống -> được cấp
    network.emit(const ConnectedEvent());
    await settle();
    expect(c.state, SessionState.ready);
    expect(network.connects, 0);
  });

  test('stays on the permission screen when the user denies the popup',
      () async {
    final c =
        build(check: PermissionResult.denied, request: PermissionResult.denied);
    addTearDown(c.dispose);

    await c.start();
    await c.toggleListening();

    expect(c.state, SessionState.needsPermission);
  });

  test('permanently denied sends the user to settings and recovers on return',
      () async {
    final c = build(
      check: PermissionResult.permanentlyDenied,
      request: PermissionResult.permanentlyDenied,
    );
    addTearDown(c.dispose);

    await c.start();
    expect(c.state, SessionState.permissionBlocked);

    await c.toggleListening();
    expect(perms.settingsOpened, 1);

    perms.onCheck =
        PermissionResult.granted; // người dùng bật quyền trong Cài đặt
    await c.resume();
    network.emit(const ConnectedEvent());
    await settle();
    expect(c.state, SessionState.ready);
    expect(network.connects, 0);
  });

  test(
      'sends image then audio with the same id, speaks matching result, ignores stale ones',
      () async {
    final c = await started();
    addTearDown(c.dispose);

    await ask(c);
    expect(c.state, SessionState.processing);
    expect(network.sent.where((event) => !event.startsWith('control:')),
        ['image:0', 'image:1', 'image:1', 'audio:1']);

    network.emit(
        const ResultEvent(requestId: 99, intent: 'READ_TEXT', text: 'cũ'));
    await settle();
    expect(c.state, SessionState.processing);

    network.emit(const ResultEvent(
        requestId: 1, intent: 'READ_TEXT', text: 'Nhà thuốc'));
    await settle();
    expect(c.state, SessionState.ready);
    expect(playback.spoken.last, 'Nhà thuốc');
  });

  test('refreshes the question frame before sending audio when time is up',
      () async {
    final c = await started(maxListen: const Duration(milliseconds: 30));
    addTearDown(c.dispose);

    await c.toggleListening();
    expect(network.sent.where((event) => !event.startsWith('control:')),
        ['image:0', 'image:1']); // safety frame, then turn frame, before audio
    expect(c.state, SessionState.listening);

    await settle(60);
    expect(network.sent.where((event) => !event.startsWith('control:')),
        ['image:0', 'image:1', 'image:1', 'audio:1']);
    expect(c.state, SessionState.processing);
  });

  test('disconnect announces once even if retries keep failing', () async {
    final c = await started();
    addTearDown(c.dispose);

    network.emit(const DisconnectedEvent());
    network.emit(const DisconnectedEvent());
    await settle();

    expect(c.state, SessionState.disconnected);
    expect(playback.spoken.where((s) => s.startsWith('Mất kết nối')),
        hasLength(1));
  });

  test('repeated identical alerts are spoken once within the cooldown',
      () async {
    final c = await started();
    addTearDown(c.dispose);
    const alert = AlertEvent(
        level: 'warning',
        label: 'person',
        direction: 'ahead',
        alertText: 'Cẩn thận, người phía trước');

    network.emit(alert);
    network.emit(alert);
    await settle();

    expect(playback.spoken.where((s) => s.contains('người')), hasLength(1));
  });

  test('gives up on a pending request after the timeout', () async {
    final c = await started(requestTimeout: const Duration(milliseconds: 10));
    addTearDown(c.dispose);

    await ask(c);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(c.state, SessionState.ready);
    expect(playback.spoken.last, contains('phản hồi chậm'));
  });

  test('END_SESSION ends the session, speaks goodbye and stops reconnecting',
      () async {
    final c = await started();
    addTearDown(c.dispose);

    await ask(c);
    network.emit(const ResultEvent(
        requestId: 1, intent: 'END_SESSION', text: 'Đã kết thúc phiên.'));
    await settle();

    expect(c.state, SessionState.ended);
    expect(network.endSessionCalled, isTrue);
    expect(playback.spoken.last, 'Đã kết thúc phiên.');

    network.emit(const DisconnectedEvent());
    await settle();
    expect(c.state, SessionState.ended);
  });

  test('startNewSession connects again after the session ended', () async {
    final c = await started();
    addTearDown(c.dispose);
    expect(network.connects, 1);

    await ask(c);
    network.emit(const ResultEvent(
        requestId: 1, intent: 'END_SESSION', text: 'Tạm biệt'));
    await settle();

    await c.startNewSession();
    expect(network.connects, 2);
    expect(c.state, SessionState.init);

    network.emit(const ConnectedEvent());
    await settle();
    expect(c.state, SessionState.ready);
  });

  test('danger alert speaks once and server controls reminder interval',
      () async {
    final c = await started();
    addTearDown(c.dispose);
    const alert = AlertEvent(
        level: 'danger',
        label: 'car',
        direction: 'ahead',
        alertText: 'Nguy hiểm! ô tô phía trước');

    network.emit(alert);
    await settle(120);

    expect(
        playback.spoken.where((s) => s.startsWith('Nguy hiểm')), hasLength(1));
  });

  test('nút kết thúc đóng phiên và bỏ phản hồi xác nhận cũ', () async {
    final c = await started();
    addTearDown(c.dispose);
    await c.requestEndSession();
    expect(c.isActive, isFalse);
    expect(c.confirmationRequired, isFalse);
    expect(network.endSessionCalled, isTrue);
    network.emit(const ResultEvent(
        requestId: 0,
        intent: 'END_SESSION',
        text: 'stale',
        confirmationRequired: true));
    await settle();
    expect(c.isActive, isFalse);
  });

  test('declining end receives a control continuation without a pending turn',
      () async {
    final c = await started();
    addTearDown(c.dispose);
    network.emit(const ResultEvent(
        requestId: 0,
        intent: 'END_SESSION',
        text: 'Kết thúc?',
        confirmationRequired: true));
    await settle();
    c.confirmEndSession(false);
    network.emit(const ResultEvent(
        requestId: 0, intent: 'CONTINUE_SESSION', text: 'Tiếp tục nhé'));
    await settle();
    expect(c.isActive, isTrue);
    expect(c.message, 'Tiếp tục nhé');
    expect(c.confirmationRequired, isFalse);
  });

  test(
      'response completion ACK waits for speech and duplicate result is ignored',
      () async {
    final c = await started();
    addTearDown(c.dispose);
    await ask(c);
    await settle();
    final speech = Completer<void>();
    playback.speechGate = speech;
    const result = ResultEvent(
        requestId: 1,
        intent: 'GENERAL_QA',
        text: 'Kết quả duy nhất',
        sessionId: 'test-session',
        requestSeq: 1);
    network.emit(result);
    await settle();
    expect(
        network.controls
            .where((event) => event['type'] == 'RESPONSE_COMPLETED'),
        isEmpty);
    speech.complete();
    await settle();
    expect(
        network.controls
            .where((event) => event['type'] == 'RESPONSE_COMPLETED')
            .single['request_id'],
        1);
    network.emit(result);
    await settle();
    expect(playback.spoken.where((text) => text == result.text), hasLength(1));
  });

  test('out of order response waits for server synchronization', () async {
    final c = await started();
    addTearDown(c.dispose);
    await ask(c);
    network.emit(const ResultEvent(
        requestId: 1,
        intent: 'GENERAL_QA',
        text: 'Chờ đồng bộ',
        requestSeq: 2));
    await settle();
    expect(playback.spoken, isNot(contains('Chờ đồng bộ')));
    expect(
        network.controls
            .any((event) => event['type'] == 'RESPONSE_SYNC_REQUEST'),
        isTrue);
    network.emit(const RequestEvent('RESPONSE_SYNC',
        {'expected_request_id': 1, 'expected_request_seq': 2}));
    await settle();
    expect(playback.spoken, contains('Chờ đồng bộ'));
  });

  test('danger duplicate event never renews speaking budget after cooldown',
      () async {
    final c = await started(alertCooldown: const Duration(milliseconds: 1));
    addTearDown(c.dispose);
    const alert = AlertEvent(
        level: 'danger',
        label: 'car',
        direction: 'ahead',
        eventId: 'hazard1',
        alertText: 'Nguy hiểm! ô tô phía trước');
    network.emit(alert);
    await settle(30);
    network.emit(alert);
    await settle(30);
    expect(
        playback.spoken.where((s) => s.startsWith('Nguy hiểm')), hasLength(1));
  });
}
