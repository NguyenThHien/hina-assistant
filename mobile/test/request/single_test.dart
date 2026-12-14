import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/modules/session/messages.dart';
import 'package:hina_mobile/modules/voice/activation.dart';

import '../support/fakes.dart';

class _Voice implements UtteranceActivation {
  final wakes = StreamController<void>.broadcast();
  final silences = StreamController<void>.broadcast();
  @override
  Stream<void> get onWake => wakes.stream;
  @override
  Stream<void> get onSilence => silences.stream;
  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
  @override
  void mute(bool muted) {}
}

class _Capture extends FakeCapture {
  bool speech = true;
  @override
  bool get heardSpeech => speech;
}

Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late FakeNetwork network;
  late FakePlayback playback;
  late _Capture capture;
  late _Voice voice;
  late SessionController c;

  setUp(() async {
    network = FakeNetwork();
    playback = FakePlayback();
    capture = _Capture();
    voice = _Voice();
    c = SessionController(
        network: network,
        camera: FakeCamera(),
        capture: capture,
        playback: playback,
        permissions:
            FakePermissions(PermissionResult.granted, PermissionResult.granted),
        voice: voice,
        frameInterval: const Duration(hours: 1));
    await c.start();
    await c.startNewSession();
    network.emit(const ConnectedEvent());
    await tick();
  });

  tearDown(() async {
    c.dispose();
    await voice.wakes.close();
    await voice.silences.close();
  });

  Future<void> sendRequest() async {
    await c.toggleListening();
    await tick();
    await c.toggleListening();
    await tick();
  }

  int audioSent() => network.sent.where((s) => s.startsWith('audio:')).length;

  test('đang xử lý thì chạm hay nói đều không mở lượt mới', () async {
    await sendRequest();
    expect(c.state, SessionState.processing);
    final starts = capture.starts;

    await c.toggleListening();
    voice.wakes.add(null);
    await tick();

    expect(c.state, SessionState.processing);
    expect(capture.starts, starts);
    expect(audioSent(), 1);
    expect(playback.spoken.last, sessionBusyMessage);
  });

  test('đang đọc câu trả lời thì là trạng thái riêng, đọc xong mới sẵn sàng',
      () async {
    await sendRequest();
    final reading = playback.speechGate = Completer<void>();
    network.emit(const ResultEvent(
        requestId: 1, intent: 'GENERAL_QA', text: 'Câu trả lời.'));
    await tick();
    expect(c.state, SessionState.speaking);

    reading.complete();
    await tick();
    expect(c.state, SessionState.ready);
  });

  test('chạm khi đang đọc thì ngắt đọc và nghe câu mới', () async {
    await sendRequest();
    final reading = playback.speechGate = Completer<void>();
    network.emit(const ResultEvent(
        requestId: 1, intent: 'GENERAL_QA', text: 'Câu trả lời.'));
    await tick();

    await c.toggleListening();
    await tick();
    expect(c.state, SessionState.listening);
    reading.complete();
    await tick();
    expect(c.state, SessionState.listening);
  });

  test('không nói gì thì nhắc một lần rồi nghe tiếp, vẫn im thì thôi',
      () async {
    capture.speech = false;
    await c.toggleListening();
    await tick();

    voice.silences.add(null);
    await tick();
    expect(playback.spoken, contains(sessionAskRequestMessage));
    expect(c.state, SessionState.listening);
    expect(capture.starts, 2);
    expect(audioSent(), 0);

    voice.silences.add(null);
    await tick();
    expect(c.state, SessionState.ready);
    expect(capture.starts, 2);
    expect(audioSent(), 0);
  });

  test('gửi xong thì báo đang xử lý', () async {
    await sendRequest();
    expect(playback.spoken.last, sessionProcessingMessage);
  });

  test('bấm Gửi thì luôn gửi dù máy không nghe ra tiếng nói', () async {
    capture.speech = false;
    await sendRequest();
    expect(audioSent(), 1);
    expect(c.state, SessionState.processing);
  });
}
