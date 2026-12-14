import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:hina_mobile/modules/voice/activation.dart';
import 'package:hina_mobile/modules/voice/capture.dart';
import 'package:hina_mobile/modules/voice/detector.dart';
import 'package:hina_mobile/shared/device/probe.dart';
import 'package:record/record.dart';

const _bytesPerSecond = 16000 * 2; // PCM16 mono 16 kHz

/// Dùng chung micro để phát hiện tiếng nói và thu cả âm thanh trước kích hoạt.
// shortcut: VAD theo năng lượng (dBFS), dễ kích nhầm ở chỗ ồn; thay bằng Silero VAD nếu thực tế kích nhầm nhiều.
class MicVad implements UtteranceActivation, DeviceProbe, AudioDeviceProbe {
  /// Cấu hình ngưỡng tiếng nói và giới hạn lượt thu.
  MicVad({
    this.thresholdDb = -40,
    this.minSpeech = const Duration(milliseconds: 200),
    this.preRoll = const Duration(seconds: 1),
    this.trailingSilence = const Duration(milliseconds: 1500),
    this.maxDuration = const Duration(seconds: 10),
    this.echoTail = const Duration(milliseconds: 500),
    this.noSpeechTimeout = const Duration(seconds: 6),
    this.wakeByVoice = true,
    AudioRecorder? recorder, // test truyền bản giả
  }) : _injected = recorder;

  final AudioRecorder? _injected;

  /// Tắt thì micro không mở nền: chỉ thu khi người dùng bấm nút.
  final bool wakeByVoice;

  /// Nút chỉnh độ nhạy: mic mỗi máy một khác, chỉnh theo thử nghiệm thực tế.
  final double thresholdDb;
  final Duration minSpeech;
  final Duration preRoll;
  final Duration trailingSilence;
  final Duration maxDuration;

  /// Bấm ghi mà im lặng thì không bắt người dùng chờ hết lượt tối đa.
  final Duration noSpeechTimeout;

  /// Tiếng loa còn vọng trong phòng sau khi đọc xong.
  final Duration echoTail;
  bool _muted = false;
  Duration _echoLeft = Duration.zero;
  final _silence = StreamController<void>.broadcast();
  late final _activity = SpeechActivity(
    thresholdDb: thresholdDb,
    minSpeech: minSpeech,
    trailingSilence: trailingSilence,
  );
  bool _boundarySent = false;
  bool _probing = false;
  int _probeMinimum = 320;
  Completer<void>? _probeData;
  Uint8List? _testAudio;
  DateTime? _lastAudioAt;
  @override
  Uint8List? get testAudio => _testAudio;

  /// Cần nhận dữ liệu micro thật; không phát sự kiện kích hoạt trong lúc kiểm tra.
  @override
  Future<void> check({int minimumBytes = 320}) async {
    // Không tự nghe thì đã kiểm được một lần là đủ, khỏi mở micro định kỳ.
    if (!wakeByVoice && _testAudio != null) return;
    await _probe(minimumBytes);
  }

  /// Mở micro (nếu chưa mở) và chờ đủ dữ liệu mới.
  Future<void> _probe(int minimumBytes) async {
    if (_sub != null &&
        (_testAudio?.length ?? 0) >= minimumBytes &&
        _lastAudioAt != null &&
        DateTime.now().difference(_lastAudioAt!) < const Duration(seconds: 1)) {
      return;
    }
    final pending = _probeData;
    if (pending != null) {
      _probeMinimum = math.max(_probeMinimum, minimumBytes);
      await pending.future;
      return;
    }
    final wasListening = _listening;
    _probeMinimum = minimumBytes;
    _testAudio = null;
    _probing = true;
    final ready = Completer<void>();
    _probeData = ready;
    try {
      _listening = true;
      await _open();
      await ready.future.timeout(const Duration(seconds: 3));
    } finally {
      _probeData = null;
      _probing = false;
      if (!wasListening) await stop();
    }
  }

  @override
  Stream<void> get onSilence => _silence.stream;

  @override
  void mute(bool muted) {
    _muted = muted;
    _echoLeft = muted ? Duration.zero : echoTail;
  }

  /// Gói âm thanh này có dính tiếng loa thì bỏ, không tính là người dùng nói.
  bool _isEcho(Uint8List chunk) {
    if (!_muted && _echoLeft <= Duration.zero) return false;
    if (!_muted) {
      _echoLeft -=
          Duration(microseconds: chunk.length * 1000000 ~/ _bytesPerSecond);
    }
    _ring.clear();
    if (!_recording) _activity.reset();
    return true;
  }

  final _wake = StreamController<void>.broadcast();
  final _buffer = BytesBuilder(copy: false);
  final _ring = <Uint8List>[];
  StreamSubscription<Uint8List>? _sub;
  Future<void>? _opening;
  int _generation = 0;
  bool _listening = false; // VAD đang bật
  bool _recording = false;
  bool _heard = false;
  Duration _triggeredSpeech = Duration.zero;

  @override
  Stream<void> get onWake => _wake.stream;

  /// Mở micro và bắt đầu phát hiện giọng nói.
  @override
  Future<void> start() async {
    if (!wakeByVoice) return;
    _listening = true;
    await _open();
  }

  /// Ngừng VAD; giữ micro nếu vẫn đang thu câu hỏi.
  @override
  Future<void> stop() async {
    if (_probing && _probeData?.isCompleted == false) {
      _probeData!.completeError(StateError('Đã dừng kiểm tra micro.'));
    }
    _listening = false;
    if (!_recording) await _close();
  }

  /// Thu câu hỏi trên cùng luồng mic này.
  late final AudioCapture capture = _Capture(this);

  /// Ghép âm thanh trước kích hoạt vào đầu lượt ghi âm mới.
  Future<void> _startRecording({required bool fromVoice}) async {
    _buffer.clear();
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
    _heard = _activity.hasSpeech;
    // Quên tiếng nói của lượt vừa thu, nếu không gói kế tiếp kích hoạt ngay.
    _activity.reset();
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
          // Không xin quyền âm thanh: trình phát giành quyền vĩnh viễn thì mic tạm
          // dừng và không bao giờ thu lại. Tiếng vọng đã được [mute] chặn riêng.
          audioInterruption: AudioInterruptionMode.none,
          echoCancel: true,
          noiseSuppress: true,
          autoGain: true),
    );
    if (generation != _generation || (!_listening && !_recording)) {
      await _rec.stop();
      return;
    }
    _sub = stream.listen(_onChunk, onError: (Object _) {
      _testAudio = null;
      _lastAudioAt = null;
      final probe = _probeData;
      if (probe != null && !probe.isCompleted) {
        probe.completeError(StateError('Micro không cung cấp được âm thanh.'));
      }
    });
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
    if (chunk.isNotEmpty) _lastAudioAt = DateTime.now();
    if (chunk.isNotEmpty) {
      final previous = _testAudio ?? Uint8List(0);
      final limit = math.max(3200, _probeMinimum);
      final combined = Uint8List(previous.length + chunk.length)
        ..setAll(0, previous)
        ..setAll(previous.length, chunk);
      _testAudio = combined.length > limit
          ? Uint8List.fromList(combined.sublist(combined.length - limit))
          : combined;
    }
    if (_probing) {
      if ((_testAudio?.length ?? 0) >= _probeMinimum &&
          _probeData?.isCompleted == false) {
        _probeData!.complete();
      }
      if (!_recording) return; // đang thu thì gói này vẫn thuộc câu nói
    }
    if (_isEcho(chunk)) return;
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
      final allowed = quiet ? math.min(remaining, trailingBytes) : remaining;
      if (allowed > 0) {
        _buffer.add(chunk.sublist(0, math.min(allowed, chunk.length)));
      }
      final len =
          Duration(microseconds: chunk.length * 1000000 ~/ _bytesPerSecond);
      _activity.add(level, len);
      final silentTooLong = !_activity.hasSpeech &&
          _buffer.length >=
              _bytesPerSecond * noSpeechTimeout.inMilliseconds ~/ 1000;
      if (!_boundarySent &&
          (_activity.ended || silentTooLong || _buffer.length >= cap)) {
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

  /// Dùng dữ liệu gần nhất của cùng luồng micro để kiểm tra kích hoạt phiên.
  @override
  Future<Uint8List> validationSample({int minimumBytes = 320}) async {
    await _mic._probe(minimumBytes);
    final audio = _mic.testAudio;
    if (audio == null || audio.isEmpty) {
      throw StateError('Chưa nhận được dữ liệu micro.');
    }
    return Uint8List.fromList(audio);
  }

  /// Bắt đầu lượt ghi âm trên micro dùng chung.
  @override
  Future<void> start({bool fromVoice = false}) =>
      _mic._startRecording(fromVoice: fromVoice);

  @override
  bool get heardSpeech => _mic._heard;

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
