import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/voice/vad.dart';
import 'package:record/record.dart';

class _FakeRecorder implements AudioRecorder {
  final chunks = StreamController<Uint8List>();

  RecordConfig? config;

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    this.config = config;
    return chunks.stream;
  }

  @override
  Future<String?> stop() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Mỗi lần mở là một luồng mới, để đếm số lần micro được mở.
class _CountingRecorder implements AudioRecorder {
  late StreamController<Uint8List> chunks;
  int starts = 0;

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    starts++;
    chunks = StreamController<Uint8List>();
    return chunks.stream;
  }

  @override
  Future<String?> stop() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _GatedRecorder implements AudioRecorder {
  final gate = Completer<Stream<Uint8List>>();
  final first = StreamController<Uint8List>();
  final resumed = StreamController<Uint8List>();
  int starts = 0;
  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    starts++;
    return starts == 1 ? gate.future : resumed.stream;
  }

  @override
  Future<String?> stop() async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 100 ms PCM16 16 kHz, mọi mẫu = [value].
Uint8List chunk(int value) {
  final d = ByteData(3200);
  for (var i = 0; i < 1600; i++) {
    d.setInt16(i * 2, value, Endian.little);
  }
  return d.buffer.asUint8List();
}

Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  test('tiếng App phát ra không được làm micro tạm dừng', () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    await vad.start();
    // Tự dừng khi mất quyền âm thanh thì sau một lần phát âm là micro điếc luôn.
    expect(rec.config!.audioInterruption, AudioInterruptionMode.none);
    await vad.stop();
  });

  test('gửi xong không được tự nghe lại vì tiếng nói của lượt vừa gửi',
      () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    var wakes = 0;
    vad.onWake.listen((_) => wakes++);
    await vad.start();
    await vad.capture.start();
    for (var i = 0; i < 5; i++) {
      rec.chunks.add(chunk(10000));
    }
    await flush();
    await vad.capture.stop();
    rec.chunks.add(chunk(0));
    await flush();
    expect(wakes, 0);
    await vad.stop();
  });

  test('tắt tự nghe: micro chỉ mở khi cần, không mở nền và không mở định kỳ',
      () async {
    final rec = _CountingRecorder();
    final vad = MicVad(recorder: rec, wakeByVoice: false);
    await vad.start();
    expect(rec.starts, 0);

    final first = vad.check(); // lần đầu vẫn phải xác nhận micro dùng được
    await flush();
    rec.chunks.add(chunk(0));
    await first;
    await vad.check();
    expect(rec.starts, 1);

    final sample = vad.capture.validationSample(); // cần âm thanh mới
    await flush();
    rec.chunks.add(chunk(0));
    expect(await sample, isNotEmpty);
    expect(rec.starts, 2);
  });

  test('lấy mẫu kiểm tra giữa lúc đang thu không làm mất câu nói', () async {
    final rec = _CountingRecorder();
    final vad = MicVad(recorder: rec, wakeByVoice: false);
    await vad.capture.start();
    final sample = vad.capture.validationSample();
    await flush();
    rec.chunks.add(chunk(10000));
    await sample;
    expect(await vad.capture.stop(), hasLength(3200));
  });

  test('bấm ghi mà không nói gì thì tự dừng sau 6 giây', () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    var boundaries = 0;
    vad.onSilence.listen((_) => boundaries++);
    await vad.capture.start();
    for (var i = 0; i < 59; i++) {
      rec.chunks.add(chunk(0));
    }
    await flush();
    expect(boundaries, 0);
    rec.chunks.add(chunk(0));
    await flush();
    expect(boundaries, 1);
    await vad.capture.stop();
  });

  test('đang đọc và ngay sau đó thì không nghe, để khỏi tự nghe tiếng mình',
      () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    var wakes = 0;
    vad.onWake.listen((_) => wakes++);
    await vad.start();
    Future<void> feed(int count) async {
      for (var i = 0; i < count; i++) {
        rec.chunks.add(chunk(10000));
      }
      await flush();
    }

    vad.mute(true);
    await feed(10);
    vad.mute(false);
    await feed(3); // tiếng vọng còn lại trong phòng
    expect(wakes, 0);
    await feed(5);
    expect(wakes, 1);
    await vad.stop();
  });

  test('tiếng Hina phát ra giữa lúc thu không lọt vào câu của người dùng',
      () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    await vad.start();
    await vad.capture.start();
    rec.chunks.add(chunk(1000));
    await flush();
    vad.mute(true);
    rec.chunks.add(chunk(9000));
    await flush();
    vad.mute(false);
    final audio = await vad.capture.stop();
    expect(audio.length, 3200);
    await vad.stop();
  });

  test('kiểm tra micro chờ đủ PCM thay vì chấp nhận gói đầu quá ngắn',
      () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    var completed = false;
    final checking = vad.check().then((_) => completed = true);
    await flush();
    rec.chunks.add(Uint8List(100));
    await flush();
    expect(completed, isFalse);
    rec.chunks.add(Uint8List(300));
    await checking;
    expect(vad.testAudio!.length, greaterThanOrEqualTo(320));
    await vad.stop();
  });

  test('kiểm tra đầu vào không tắt VAD đang dùng chung micro', () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    var wakes = 0;
    vad.onWake.listen((_) => wakes++);
    await vad.start();
    final checking = vad.check();
    await flush();
    rec.chunks.add(chunk(0));
    await checking;
    for (var i = 0; i < 3; i++) {
      rec.chunks.add(chunk(10000));
    }
    await flush();
    expect(wakes, 1);
    await vad.stop();
  });

  test('Nút bắt đầu không nhận tiếng kích hoạt cũ là câu đang nói', () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    var boundaries = 0;
    vad.onSilence.listen((_) => boundaries++);
    await vad.start();
    for (var i = 0; i < 3; i++) {
      rec.chunks.add(chunk(10000));
    }
    await flush();
    await vad.capture.start();
    for (var i = 0; i < 15; i++) {
      rec.chunks.add(chunk(0));
    }
    await flush();
    expect(boundaries, 0);
    await vad.capture.stop();
    await vad.stop();
  });

  test('stop and resume during a pending mic open obtains a fresh stream',
      () async {
    final rec = _GatedRecorder();
    final vad = MicVad(recorder: rec);
    var wakes = 0;
    vad.onWake.listen((_) => wakes++);
    final opening = vad.start();
    await flush();
    await vad.stop();
    final resuming = vad.start();
    rec.gate.complete(rec.first.stream);
    await Future.wait([opening, resuming]);
    expect(rec.starts, 2);
    for (var i = 0; i < 3; i++) {
      rec.resumed.add(chunk(10000));
    }
    await flush();
    expect(wakes, 1);
    await vad.stop();
  });
  test('automatic speech includes a full second before speech onset', () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    vad.onWake.listen((_) => vad.capture.start(fromVoice: true));
    await vad.start();
    for (var i = 0; i < 20; i++) {
      rec.chunks.add(chunk(i + 1));
    }
    await flush();
    for (var i = 0; i < 3; i++) {
      rec.chunks.add(chunk(10000));
    }
    await flush();
    final audio = await vad.capture.stop();
    expect(audio.length, 13 * 3200);
    expect(audio.buffer.asByteData().getInt16(0, Endian.little), 11);
    await vad.stop();
  });
  test(
      'records no more than ten seconds including pre-roll and ends on silence',
      () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    var boundaries = 0;
    vad.onSilence.listen((_) => boundaries++);
    await vad.start();
    for (var i = 0; i < 10; i++) {
      rec.chunks.add(chunk(0));
    }
    await flush();
    await vad.capture.start(fromVoice: true);
    for (var i = 0; i < 5; i++) {
      rec.chunks.add(chunk(10000));
    }
    for (var i = 0; i < 15; i++) {
      rec.chunks.add(chunk(0));
    }
    await flush();
    expect(boundaries, 1);
    for (var i = 0; i < 110; i++) {
      rec.chunks.add(chunk(10000));
    }
    await flush();
    final audio = await vad.capture.stop();
    expect(audio.length,
        96000); // 1 giây pre-roll, 0,5 giây nói, 1,5 giây im lặng cuối
    expect(boundaries, 1);
    await vad.stop();
  });

  test('continuous speech caps all recorded PCM at ten seconds', () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    var boundaries = 0;
    vad.onSilence.listen((_) => boundaries++);
    await vad.start();
    for (var i = 0; i < 10; i++) {
      rec.chunks.add(chunk(0));
    }
    await flush();
    await vad.capture.start();
    for (var i = 0; i < 110; i++) {
      rec.chunks.add(chunk(10000));
    }
    await flush();
    final audio = await vad.capture.stop();
    expect(audio.length, 320000);
    expect(boundaries, 1);
    await vad.stop();
  });
  test('bấm nút rồi nói xong thì tự gửi, chưa nói thì vẫn chờ', () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    var boundaries = 0;
    vad.onSilence.listen((_) => boundaries++);
    await vad.capture.start();
    for (var i = 0; i < 30; i++) {
      rec.chunks.add(chunk(0));
    }
    await flush();
    expect(boundaries, 0);
    for (var i = 0; i < 5; i++) {
      rec.chunks.add(chunk(10000));
    }
    for (var i = 0; i < 20; i++) {
      rec.chunks.add(chunk(0));
    }
    await flush();
    expect(boundaries, 1);
    await vad.capture.stop();
  });

  test('dbfs: im lặng rất thấp, toàn thang ≈ 0', () {
    expect(dbfs(chunk(0)), -96);
    expect(dbfs(chunk(32767)), closeTo(0, 0.01));
    expect(dbfs(chunk(1000)), lessThan(-30)); // ồn nền nhỏ không kích hoạt
  });

  test('nói to liên tục đủ lâu thì kích hoạt; tiếng ngắn hoặc nhỏ thì không',
      () async {
    final rec = _FakeRecorder();
    final vad = MicVad(recorder: rec);
    var wakes = 0;
    vad.onWake.listen((_) => wakes++);
    await vad.start();

    rec.chunks
      ..add(chunk(10000)) // 100 ms to rồi im: tiếng động ngắn
      ..add(chunk(0))
      ..add(chunk(100))
      ..add(chunk(100))
      ..add(chunk(100));
    await flush();
    expect(wakes, 0);

    rec.chunks
      ..add(chunk(10000))
      ..add(chunk(10000))
      ..add(chunk(10000)); // 300 ms ≥ 250 ms
    await flush();
    expect(wakes, 1);
  });

  test('bản thu bắt đầu bằng pre-roll để không mất chữ đầu', () async {
    final rec = _FakeRecorder();
    final vad =
        MicVad(recorder: rec, preRoll: const Duration(milliseconds: 200));
    await vad.start();
    for (var i = 0; i < 5; i++) {
      rec.chunks.add(chunk(i + 1));
    }
    await flush();

    await vad.capture.start();
    rec.chunks.add(chunk(99));
    await flush();
    final audio = await vad.capture.stop();

    final samples = audio.buffer.asByteData(audio.offsetInBytes);
    expect(audio.length, 3 * 3200); // 200 ms pre-roll + 100 ms thu
    expect(
        samples.getInt16(0, Endian.little), 4); // giữ 2 khung gần nhất (4, 5)
    expect(samples.getInt16(2 * 3200, Endian.little), 99);
  });
}
