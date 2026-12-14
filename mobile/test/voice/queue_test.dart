import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/voice/playback.dart';
import 'package:hina_mobile/modules/voice/queue.dart';

class _FakePlayback implements AudioPlayback {
  final spoken = <String>[];
  bool holdNext = false;
  Completer<void>? _gate;
  final played = <int>[];
  Object? playError;
  Object? speakError;

  @override
  Future<void> play(Uint8List mp3) async {
    played.add(mp3.length);
    if (playError case final e?) throw e;
  }

  @override
  Future<void> speak(String text) async {
    spoken.add(text);
    if (speakError case final e?) throw e;
    if (holdNext) {
      holdNext = false;
      _gate = Completer<void>();
      await _gate!.future;
    }
  }

  @override
  Future<void> stop() async {
    final gate = _gate;
    _gate = null;
    if (gate != null && !gate.isCompleted) gate.complete();
  }
}

Future<void> _settle([int ms = 80]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  test('danger interrupts a pending decode recovery immediately', () async {
    final playback = _FakePlayback()..playError = Exception('codec');
    final recovery = Completer<String?>();
    final queue = SpeechQueue(playback, repeatGap: Duration.zero);
    queue.result('original',
        audio: Uint8List(1), recover: () => recovery.future);
    await _settle(1);
    queue.danger('danger');
    await _settle();
    expect(playback.spoken.take(3), ['danger', 'danger', 'danger']);
    recovery.complete('original');
    await queue.whenIdle;
  });
  test('danger does not wait for failed speech notification', () async {
    final playback = _FakePlayback()..speakError = StateError('tts');
    final notification = Completer<void>();
    final queue = SpeechQueue(playback, repeatGap: Duration.zero,
        onFailure: (text, output, isCurrent) async {
      await notification.future;
    });
    queue.result('original');
    await _settle(1);
    playback.speakError = null;
    queue.danger('danger');
    await _settle(5);
    expect(playback.spoken, contains('danger'));
    notification.complete();
    await queue.whenIdle;
  });
  test('decode failure waits for server text', () async {
    final playback = _FakePlayback()..playError = Exception('codec');
    final fallback = Completer<String?>();
    final queue = SpeechQueue(playback);
    queue.result('original',
        audio: Uint8List(1), recover: () => fallback.future);
    await _settle(1);
    expect(playback.spoken, isEmpty);
    fallback.complete('server text');
    await queue.whenIdle;
    expect(playback.spoken, ['server text']);
  });
  test('clear cancels late fallback', () async {
    final playback = _FakePlayback()..playError = Exception('codec');
    final fallback = Completer<String?>();
    final queue = SpeechQueue(playback);
    queue.result('original',
        audio: Uint8List(1), recover: () => fallback.future);
    await _settle(1);
    await queue.clear();
    fallback.complete('late');
    await queue.whenIdle;
    expect(playback.spoken, isEmpty);
  });
  test('local failure reports original answer and completes idle', () async {
    final playback = _FakePlayback()..speakError = Exception('tts');
    final failures = <String>[];
    final queue =
        SpeechQueue(playback, onFailure: (text, output, isCurrent) async {
      failures.add(text);
    });
    queue.result('answer');
    await queue.whenIdle;
    expect(failures, ['answer']);
  });

  test(
      'long local answers preserve all text in chunks bounded to 1000 characters',
      () async {
    final playback = _FakePlayback();
    final text = '${'a' * 1000}${'b' * 1000}${'c' * 501}';
    SpeechQueue(playback).result(text);
    await _settle();
    expect(playback.spoken.every((chunk) => chunk.length <= 1000), isTrue);
    expect(playback.spoken, hasLength(3));
    expect(playback.spoken.join(), text);
  });

  test(
      'warning interrupts long answer before any further chunk and then replays it',
      () async {
    final playback = _FakePlayback()..holdNext = true;
    final queue = SpeechQueue(playback);
    final text = '${'a' * 1000}${'b' * 1000}${'c' * 501}';
    queue.result(text);
    await _settle(1);
    queue.warning('warning');
    await _settle();
    expect(playback.spoken.first, 'a' * 1000);
    expect(playback.spoken[1], 'warning');
    expect(playback.spoken.skip(2).join(), text);
  });

  test('ending while a text chunk is speaking discards the remaining chunks',
      () async {
    final playback = _FakePlayback()..holdNext = true;
    final queue = SpeechQueue(playback);
    queue.result('a' * 2501);
    await _settle(1);
    await queue.clear();
    await _settle();
    expect(playback.spoken, ['a' * 1000]);
  });
  test(
      'interrupted normal result resumes after danger without dropping the next result',
      () async {
    final playback = _FakePlayback()..holdNext = true;
    final queue =
        SpeechQueue(playback, repeatGap: const Duration(milliseconds: 1));
    queue.result('first answer');
    await _settle(1);
    queue.result('second answer');
    queue.danger('danger');
    await _settle();
    expect(playback.spoken, [
      'first answer',
      'danger',
      'danger',
      'danger',
      'first answer',
      'second answer'
    ]);
  });

  test('interrupted normal result resumes after a warning', () async {
    final playback = _FakePlayback()..holdNext = true;
    final queue = SpeechQueue(playback);
    queue.result('answer');
    await _settle(1);
    queue.warning('warning');
    await _settle();
    expect(playback.spoken, ['answer', 'warning', 'answer']);
  });
  test('warning waits for the current danger repetition budget', () async {
    final playback = _FakePlayback();
    final queue =
        SpeechQueue(playback, repeatGap: const Duration(milliseconds: 20));
    queue.danger('danger');
    await _settle(5);
    queue.warning('warning');
    await _settle(80);
    expect(playback.spoken, ['danger', 'danger', 'danger', 'warning']);
  });
  test('warning interrupts and precedes queued results', () async {
    final playback = _FakePlayback()..holdNext = true;
    final queue = SpeechQueue(playback);
    queue.announce('speaking');
    await _settle(1);
    queue.result('answer');
    queue.warning('warning');
    await _settle();
    expect(playback.spoken, ['speaking', 'warning', 'answer']);
  });

  test('goodbye marks speaking so it cannot activate foreground VAD', () async {
    final playback = _FakePlayback()..holdNext = true;
    final queue = SpeechQueue(playback);
    unawaited(queue.sayNow('goodbye'));
    await _settle(1);
    expect(queue.isSpeaking, isTrue);
    await queue.clear();
  });
  test('cảnh báo ngắt lời đang đọc và được đọc ngay', () async {
    final playback = _FakePlayback()..holdNext = true;
    final queue =
        SpeechQueue(playback, repeatGap: const Duration(milliseconds: 5));

    queue.announce('câu dài');
    await Future<void>.delayed(Duration.zero);
    expect(playback.spoken, ['câu dài']);

    queue.danger('Nguy hiểm');
    await _settle();

    expect(playback.spoken, ['câu dài', 'Nguy hiểm', 'Nguy hiểm', 'Nguy hiểm']);
  });

  test('cảnh báo lặp đúng 3 lần', () async {
    final playback = _FakePlayback();
    final queue =
        SpeechQueue(playback, repeatGap: const Duration(milliseconds: 1));

    queue.danger('Có xe');
    await _settle();

    expect(playback.spoken, ['Có xe', 'Có xe', 'Có xe']);
  });

  test('cảnh báo mới thay cảnh báo đang lặp', () async {
    final playback = _FakePlayback();
    final queue =
        SpeechQueue(playback, repeatGap: const Duration(milliseconds: 50));

    queue.danger('Có xe');
    await _settle(10);
    queue.danger('Có hố');
    await _settle(200);

    expect(playback.spoken.first, 'Có xe');
    expect(playback.spoken.where((t) => t == 'Có hố').length, 3);
    expect(playback.spoken.where((t) => t == 'Có xe').length, 1);
  });

  test('kết quả chờ sau khi đọc xong cảnh báo', () async {
    final playback = _FakePlayback();
    final queue =
        SpeechQueue(playback, repeatGap: const Duration(milliseconds: 1));

    queue.announce('A');
    queue.danger('D');
    await _settle();

    expect(playback.spoken, ['D', 'D', 'D', 'A']);
  });

  test('kết quả mới thay kết quả chưa đọc', () async {
    final playback = _FakePlayback();
    final queue = SpeechQueue(playback);

    queue.result('A');
    queue.result('B');
    await _settle();

    expect(playback.spoken, ['A', 'B']);
  });

  test('hàng đợi giới hạn 8 câu, bỏ câu cũ nhất', () async {
    final playback = _FakePlayback();
    final queue = SpeechQueue(playback);
    for (var i = 1; i <= 20; i++) {
      queue.announce('$i');
    }
    await _settle();

    expect(playback.spoken.length, 8);
    expect(playback.spoken.first, '13');
    expect(playback.spoken.last, '20');
  });

  test('clear bỏ câu chờ và không đọc tiếp', () async {
    final playback = _FakePlayback()..holdNext = true;
    final queue = SpeechQueue(playback);

    queue.announce('A');
    await Future<void>.delayed(Duration.zero);
    queue.announce('B');
    await queue.clear();
    await _settle();

    expect(playback.spoken, ['A']);
  });

  test('kết quả có MP3 thì phát MP3, không đọc text', () async {
    final playback = _FakePlayback();
    SpeechQueue(playback)
        .result('xin chào', audio: Uint8List.fromList([1, 2, 3]));
    await _settle();
    expect(playback.played, [3]);
    expect(playback.spoken, isEmpty);
  });

  test('phát MP3 lỗi thì đọc text bằng TTS máy', () async {
    final playback = _FakePlayback()..playError = Exception('codec');
    SpeechQueue(playback).result('xin chào', audio: Uint8List.fromList([1]));
    await _settle();
    expect(playback.spoken, ['xin chào']);
  });
}
