import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/modules/voice/activation.dart';

import '../support/fakes.dart';

class DialogueVoice implements VoiceActivation {
  final wakes = StreamController<void>.broadcast();
  bool running = false;
  @override
  Stream<void> get onWake => wakes.stream;
  @override
  Future<void> start() async {
    running = true;
  }

  @override
  Future<void> stop() async {
    running = false;
  }
}

class DialogueCapture extends FakeCapture {
  bool empty = false;
  bool failStart = false;
  @override
  Future<void> start({bool fromVoice = false}) async {
    if (failStart) throw Exception('microphone');
    await super.start(fromVoice: fromVoice);
  }

  @override
  Future<Uint8List> stop() async => empty ? Uint8List(0) : super.stop();
}

Future<void> tick([int ms = 15]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late FakeNetwork network;
  late FakePlayback playback;
  late DialogueCapture capture;
  late SessionController c;
  late DialogueVoice voice;
  var disposed = false;
  Future<void> setup() async {
    disposed = false;
    network = FakeNetwork();
    playback = FakePlayback();
    capture = DialogueCapture();
    voice = DialogueVoice();
    c = SessionController(
        network: network,
        camera: FakeCamera(),
        capture: capture,
        playback: playback,
        voice: voice,
        permissions:
            FakePermissions(PermissionResult.granted, PermissionResult.granted),
        clarificationResponseTimeout: const Duration(milliseconds: 60),
        audioReceiptTimeout: const Duration(milliseconds: 35),
        requestTimeout: const Duration(milliseconds: 500),
        frameInterval: const Duration(hours: 1));
    addTearDown(() {
      if (!disposed) c.dispose();
    });
    addTearDown(voice.wakes.close);
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await tick();
    await c.toggleListening();
    await c.toggleListening();
  }

  void prompt(
      {String code = 'INTENT_CLARIFICATION_REQUIRED',
      int id = 1,
      int promptId = 7}) {
    network.emit(ServerEvent.fromJson({
      'type': code,
      'request_id': id,
      'message': 'Question?',
      'target_obj': 'bottle',
      'prompt_id': promptId,
      'confirmation_id': 'confirmation-$promptId'
    })!);
  }

  test('parses all NLU prompts and partial results', () {
    for (final code in [
      'INTENT_CLARIFICATION_REQUIRED',
      'TARGET_CONFIRMATION_REQUIRED',
      'TARGET_CLARIFICATION_REQUIRED'
    ]) {
      final dynamic event = ServerEvent.fromJson({
        'type': code,
        'request_id': 4,
        'message': 'Question?',
        'target_obj': 'bottle',
        'prompt_id': 3
      });
      expect(event, isNotNull);
      expect(event.requestId, 4);
      expect(event.code, code);
      expect(event.targetObj, 'bottle');
      expect(event.promptId, 3);
      expect(
          ServerEvent.fromJson(
              {'type': code, 'request_id': '4', 'message': 'bad'}),
          isNull);
    }
    final dynamic partial = ServerEvent.fromJson(
        {'type': 'NLU_PARTIAL_RESULT', 'request_id': 4, 'message': 'Part'});
    expect(partial, isNotNull);
    expect(partial.requestId, 4);
    expect(partial.message, 'Part');
  });
  test('response timer starts after speech, keeps request and prompt identity',
      () async {
    await setup();
    final gate = playback.speechGate = Completer<void>();
    prompt(code: 'TARGET_CONFIRMATION_REQUIRED');
    await tick(90);
    await c.toggleListening();
    expect(capture.starts, 1);
    expect(network.sent.where((s) => s.contains('TIMEOUT')), isEmpty);
    gate.complete();
    await tick(90);
    expect(
        network.sent,
        contains(
            'control:{type: CONFIRMATION_TIMEOUT, request_id: 1, prompt_id: 7}'));
    expect(network.sent.where((s) => s.contains('type: cancel')), isEmpty);
    expect(c.state, SessionState.processing);
  });
  test('response has new audio id linked to original request and cancels timer',
      () async {
    await setup();
    prompt();
    await tick();
    expect(capture.starts, 1);
    await c.toggleListening();
    expect(c.state, SessionState.listening);
    await tick(80);
    expect(network.sent.where((s) => s.contains('TIMEOUT')), isEmpty);
    await c.toggleListening();
    network.emit(const AudioReceivedEvent(2));
    await tick(60);
    expect(network.sent.where((s) => s.startsWith('audio:')), hasLength(2));
    expect(network.sent, contains('audio:2'));
    expect(c.state, SessionState.processing);
  });
  test('partial result speaks while final result remains pending', () async {
    await setup();
    network.emit(const AudioReceivedEvent(1));
    network.emit(ServerEvent.fromJson({
      'type': 'NLU_PARTIAL_RESULT',
      'request_id': 1,
      'message': 'Partial'
    })!);
    await tick();
    expect(playback.spoken, contains('Partial'));
    expect(c.state, SessionState.processing);
    network.emit(
        const ResultEvent(requestId: 1, intent: 'READ_TEXT', text: 'Final'));
    await tick();
    expect(playback.spoken, contains('Final'));
  });
  for (final failure in ['empty', 'start', 'stop']) {
    test('$failure response cancels root without implicit acceptance',
        () async {
      await setup();
      prompt(code: 'TARGET_CONFIRMATION_REQUIRED');
      await tick();
      capture.empty = failure == 'empty';
      capture.failStart = failure == 'start';
      await c.toggleListening();
      capture.failStart = false;
      if (failure == 'stop') capture.stopError = Exception('capture');
      if (failure != 'start') await c.toggleListening();
      await tick(90);
      expect(network.sent, contains('control:{type: cancel, request_id: 1}'));
      expect(network.sent.where((s) => s.contains('TIMEOUT')), isEmpty);
      expect(c.state, SessionState.ready);
    });
  }
  test('stale and duplicate prompts cannot replace response timer', () async {
    await setup();
    prompt();
    await tick(35);
    prompt(id: 99);
    prompt();
    await tick(40);
    expect(playback.spoken.where((s) => s == 'Question?'), hasLength(1));
    expect(network.sent.where((s) => s.contains('CLARIFICATION_TIMEOUT')),
        hasLength(1));
  });
  test('wake during question is ignored and response wake reuses root',
      () async {
    await setup();
    final gate = playback.speechGate = Completer<void>();
    prompt();
    await tick();
    voice.wakes.add(null);
    await tick();
    expect(capture.starts, 1);
    expect(voice.running, isFalse);
    gate.complete();
    await tick();
    expect(voice.running, isTrue);
    voice.wakes.add(null);
    await tick();
    expect(c.state, SessionState.listening);
    await c.toggleListening();
    network.emit(const AudioReceivedEvent(2));
    await tick(80);
    expect(network.sent.where((s) => s.startsWith('audio:')), hasLength(2));
    expect(network.sent.where((s) => s.contains('TIMEOUT')), isEmpty);
  });

  for (final action in ['disconnect', 'pause', 'end', 'dispose']) {
    test('$action while question speaks prevents response timer and capture',
        () async {
      await setup();
      final gate = playback.speechGate = Completer<void>();
      prompt();
      await tick();
      switch (action) {
        case 'disconnect':
          network.emit(const DisconnectedEvent());
          await tick();
        case 'pause':
          await c.pause();
        case 'end':
          await c.requestEndSession();
        case 'dispose':
          c.dispose();
          disposed = true;
      }
      gate.complete();
      await tick(90);
      expect(capture.starts, 1);
      expect(network.sent.where((s) => s.contains('TIMEOUT')), isEmpty);
    });
  }

  test('second prompt invalidates first timer and preserves correlation',
      () async {
    await setup();
    prompt();
    await tick(35);
    prompt(promptId: 8);
    await tick(35);
    expect(network.sent.where((s) => s.contains('TIMEOUT')), isEmpty);
    await tick(40);
    expect(
        network.sent,
        contains(
            'control:{type: CLARIFICATION_TIMEOUT, request_id: 1, prompt_id: 8}'));
  });

  test('follow-up receipt still requires ACK and cancels root on failure',
      () async {
    await setup();
    prompt();
    await tick();
    await c.toggleListening();
    await c.toggleListening();
    final recovered = Completer<void>();
    void check() {
      if (c.state == SessionState.ready && !recovered.isCompleted) {
        recovered.complete();
      }
    }

    c.addListener(check);
    check();
    try {
      await recovered.future.timeout(const Duration(seconds: 2));
    } finally {
      c.removeListener(check);
    }
    expect(network.sent, contains('control:{type: cancel, request_id: 1}'));
    expect(c.state, SessionState.ready);
  });

  test('terminal NLU errors speak exact message before listening', () async {
    const messages = {
      'NLU_UNAVAILABLE': 'Hina chưa xử lý được, bạn thử lại sau.',
      'NLU_PROCESSING_ERROR': 'Hina chưa xử lý được, bạn thử lại sau.',
      'NLU_TIMEOUT': 'Hina chưa xử lý được, bạn thử lại sau.',
      'NLU_INVALID_RESULT': 'Hina chưa xử lý được, bạn nói lại nhé.',
      'NLU_CLARIFICATION_FAILED': 'Hina chưa hiểu, bạn nói yêu cầu khác nhé.',
      'TARGET_CLARIFICATION_FAILED': 'Chưa rõ đồ vật, bạn nói lại nhé.',
      'UNSUPPORTED_INTENT': 'Hina chưa làm được việc này.',
    };
    await setup();
    var id = 1;
    for (final entry in messages.entries) {
      final gate = playback.speechGate = Completer<void>();
      network
          .emit(ErrorEvent(requestId: id, code: entry.key, message: 'wrong'));
      await tick();
      expect(c.state, SessionState.speaking);
      expect(playback.spoken.last, entry.value);
      gate.complete();
      await tick();
      expect(c.state, SessionState.ready);
      await c.toggleListening();
      await c.toggleListening();
      id++;
    }
  });
}
