import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:hina_mobile/audio/audio_capture.dart';
import 'package:hina_mobile/voice/voice_activation.dart';
import 'package:hina_mobile/voice/speech_activity.dart';
import 'package:record/record.dart';

const _bytesPerSecond = 16000 * 2; // PCM16 mono 16 kHz

/// Dùng chung micro để phát hiện tiếng nói và thu cả âm thanh trước kích hoạt.
// shortcut: VAD theo năng lượng (dBFS), dễ kích nhầm ở chỗ ồn; thay bằng Silero VAD nếu thực tế kích nhầm nhiều.
class MicVad implements UtteranceActivation {
  /// Cấu hình ngưỡng tiếng nói và giới hạn lượt thu.
  MicVad({
    this.thresholdDb = -40,
    this.minSpeech = const Duration(milliseconds: 200),
    this.preRoll = const Duration(seconds: 1),
    this.trailingSilence = const Duration(seconds: 1),
    this.maxDuration = const Duration(seconds: 10),
    AudioRecorder? recorder, // test truyền bản giả
  }) : _injected = recorder;

  final AudioRecorder? _injected;

  /// Nút chỉnh độ nhạy: mic mỗi máy một khác, chỉnh theo thử nghiệm thực tế.
  final double thresholdDb;
  final Duration minSpeech;
  final Duration preRoll;
  final Duration trailingSilence;
  final Duration maxDuration;
  final _silence = StreamController<void>.broadcast();
  late final _activity = SpeechActivity(
    thresholdDb: thresholdDb,
    minSpeech: minSpeech,
    trailingSilence: trailingSilence,
  );
  bool _boundarySent = false;

  @override
  Stream<void> get onSilence => _silence.stream;

  final _wake = StreamController<void>.broadcast();
  final _buffer = BytesBuilder(copy: false);
  final _ring = <Uint8List>[];
  StreamSubscription<Uint8List>? _sub;
  Future<void>? _opening;
  int _generation = 0;
  bool _listening = false; // VAD đang bật
  bool _recording = false;
  bool _autoEndOnSilence = false;
  Duration _triggeredSpeech = Duration.zero;

  @override
  Stream<void> get onWake => _wake.stream;

  /// Mở micro và bắt đầu phát hiện giọng nói.
  @override
  Future<void> start() async {
    _listening = true;
    await _open();
  }

  /// Ngừng VAD; giữ micro nếu vẫn đang thu câu hỏi.
  @override
  Future<void> stop() async {
    _listening = false;
    if (!_recording) await _close();
  }

  /// Thu câu hỏi trên cùng luồng mic này.
  late final AudioCapture capture = _Capture(this);

  /// Ghép âm thanh trước kích hoạt vào đầu lượt ghi âm mới.
  Future<void> _startRecording({required bool fromVoice}) async {
    _buffer.clear();
    _autoEndOnSilence = fromVoice;
    if (!fromVoice) _triggeredSpeech = Duration.zero;
    var skip = _ring.fold<int>(0, (n, c) => n + c.length) -
        _bytesPerSecond *
            (preRoll + _triggeredSpeech).inMicroseconds ~/
            1000000;
    for (final c in _ring) {
      if (skip >= c.length) {
        skip -= c.length;
        continue;
      }
      _buffer.add(skip > 0 ? Uint8List.sublistView(c, skip) : c);
      skip = 0;
    }
    _activity.reset(hasSpeech: fromVoice);
    _triggeredSpeech = Duration.zero;
    _ring.clear();
    _recording = true;
    _boundarySent = false;
    await _open();
  }

  /// Trả âm thanh đã thu và nhả micro nếu không còn cần.
  Future<Uint8List> _stopRecording() async {
    _recording = false;
    final audio = _buffer.takeBytes();
    if (!_listening) await _close();
    return audio;
  }

  /// Mở tài nguyên một lần và chờ tác vụ đang chạy.
  Future<void> _open() async {
    while (_sub == null && (_listening || _recording)) {
      if (_opening case final pending?) {
        await pending;
        continue;
      }
      final opening = _openStream();
      _opening = opening;
      try {
        await opening;
      } finally {
        if (identical(_opening, opening)) _opening = null;
      }
    }
  }

  /// Mở luồng PCM16; bỏ luồng nếu lượt mở đã bị hủy.
  Future<void> _openStream() async {
    final generation = _generation;
    final stream = await _rec.startStream(
      const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
          // TTS lấy quyền âm thanh tạm thời; mic phải tự nghe lại khi đọc xong.
          audioInterruption: AudioInterruptionMode.pauseResume,
          echoCancel: true,
          noiseSuppress: true,
          autoGain: true),
    );
    if (generation != _generation || (!_listening && !_recording)) {
      await _rec.stop();
      return;
    }
    _sub = stream.listen(_onChunk);
  }

  /// Dừng micro và xóa bộ đệm phát hiện giọng nói.
  Future<void> _close() async {
    _generation++;
    await _rec.stop();
    await _sub?.cancel();
    _sub = null;
    _ring.clear();
    _activity.reset();
  }

  late final AudioRecorder _rec = _injected ?? AudioRecorder();

  /// Tích lũy PCM, phát hiện tiếng nói và báo kết thúc lượt thu.
  void _onChunk(Uint8List chunk) {
    if (_recording) {
      if (_boundarySent) return;
      final cap = _bytesPerSecond * maxDuration.inMilliseconds ~/ 1000;
      final remaining = cap - _buffer.length;
      final level = dbfs(chunk);
      final quiet = _activity.hasSpeech &&
          level < thresholdDb - _activity.releaseMarginDb;
      final trailingBytes = _bytesPerSecond *
          (trailingSilence - _activity.quiet).inMicroseconds ~/
          1000000;
      final allowed = _autoEndOnSilence && quiet
          ? math.min(remaining, trailingBytes)
          : remaining;
      if (allowed > 0) {
        _buffer.add(chunk.sublist(0, math.min(allowed, chunk.length)));
      }
      final len =
          Duration(microseconds: chunk.length * 1000000 ~/ _bytesPerSecond);
      _activity.add(level, len);
      if (!_boundarySent &&
          ((_autoEndOnSilence && _activity.ended) || _buffer.length >= cap)) {
        _boundarySent = true;
        _silence.add(null);
      }
      return;
    }
    _ring.add(chunk);
    var kept = _ring.fold<int>(0, (n, c) => n + c.length);
    // Giữ thêm phần trễ phát hiện để đủ âm thanh trước khi nói.
    final limit =
        _bytesPerSecond * (preRoll + minSpeech).inMicroseconds ~/ 1000000 +
            chunk.length;
    while (kept > limit && _ring.isNotEmpty) {
      final excess = kept - limit;
      final first = _ring.removeAt(0);
      if (first.length > excess) {
        _ring.insert(0, Uint8List.sublistView(first, excess));
        kept = limit;
      } else {
        kept -= first.length;
      }
    }
    if (!_listening) {
      _activity.reset();
      return;
    }
    final len =
        Duration(microseconds: chunk.length * 1000000 ~/ _bytesPerSecond);
    _activity.add(dbfs(chunk), len);
    if (_activity.hasSpeech) {
      _triggeredSpeech = _activity.detectedSpeech;
      _activity.reset();
      _wake.add(null);
    }
  }
}

class _Capture implements AudioCapture {
  /// Dùng chung micro VAD để thu câu hỏi.
  _Capture(this._mic);

  final MicVad _mic;

  /// Bắt đầu lượt ghi âm trên micro dùng chung.
  @override
  Future<void> start({bool fromVoice = false}) =>
      _mic._startRecording(fromVoice: fromVoice);

  /// Kết thúc lượt ghi âm và trả PCM16 mono 16 kHz.
  @override
  Future<Uint8List> stop() => _mic._stopRecording();
}

/// Mức năng lượng RMS của PCM16 little-endian, tính theo dBFS (0 = to nhất, im lặng ≈ -96).
double dbfs(Uint8List pcm) {
  final samples = pcm.buffer.asByteData(pcm.offsetInBytes, pcm.lengthInBytes);
  final n = pcm.lengthInBytes ~/ 2;
  if (n == 0) return -96;
  var sum = 0.0;
  for (var i = 0; i < n; i++) {
    final s = samples.getInt16(i * 2, Endian.little) / 32768;
    sum += s * s;
  }
  final rms = math.sqrt(sum / n);
  return rms == 0 ? -96 : 20 * math.log(rms) / math.ln10;
}
