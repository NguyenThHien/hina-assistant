import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:hina_mobile/modules/voice/clips.dart';
import 'package:hina_mobile/shared/device/probe.dart';

/// Lỗi đầu ra cần báo bằng chữ và rung thay vì thử giọng đọc khác.
class AudioOutputException implements Exception {
  /// Giữ lỗi thiết bị gốc.
  const AudioOutputException(this.cause);
  final Object cause;
}

abstract class SpeechFailurePlayback {
  /// Phát câu báo lỗi đã thu sẵn, độc lập với bộ TTS hệ thống.
  Future<void> playSpeechFailure();
}

abstract class AudioPlayback {
  /// Đọc văn bản bằng TTS tiếng Việt của điện thoại.
  Future<void> speak(String text);

  /// Phát audio TTS của server (WAV hoặc MP3), chờ tới khi phát xong hoặc bị [stop].
  Future<void> play(Uint8List audio);

  /// Dừng phần âm thanh đang phát.
  Future<void> stop();
}

/// Tiếng bíp cho người không nhìn màn hình: bắt đầu ghi và đã gửi.
enum Cue { listening, sent }

abstract class CuePlayback {
  /// Phát một tiếng bíp ngắn, không chen vào hàng đợi lời đọc.
  Future<void> playCue(Cue cue);
}

abstract class SafetyPlayback {
  /// Phát tín hiệu đóng gói trước câu cảnh báo.
  Future<void> playSafetySignal();

  /// Chỉ chờ bắt đầu TTS trong giới hạn cảnh báo.
  Future<void> speakAlert(String text, Duration startTimeout);
}

/// Phát TTS máy chủ; dùng TTS cục bộ cho trạng thái và nội dung thiếu âm thanh.
class TtsAudioPlayback
    implements
        AudioPlayback,
        SpeechFailurePlayback,
        SafetyPlayback,
        CuePlayback,
        DeviceProbe {
  final _tts = FlutterTts();
  late final _player = AudioPlayer();
  late final _cuePlayer = AudioPlayer();
  bool _ready = false;
  Completer<void>? _cancelSpeech;
  Completer<void>? _playDone;
  Completer<void>? _speechStarted;
  int _outputGeneration = 0;

  /// Không xin quyền âm thanh: xin quyền sẽ làm micro đang thu bị tạm dừng.
  @override
  Future<void> playCue(Cue cue) async {
    await _cuePlayer.setAudioContext(AudioContext(
        android:
            const AudioContextAndroid(audioFocus: AndroidAudioFocus.none)));
    await _cuePlayer.play(AssetSource('audio/cue-${cue.name}.wav'));
  }

  /// Kiểm tra giọng tiếng Việt và khả năng nạp âm báo trước khi mở phiên.
  @override
  Future<void> check() async {
    await _ensureReady();
    await _player.setSource(AssetSource('audio/safety-alert.wav'));
  }

  /// Thiết lập TTS tiếng Việt một lần trước khi đọc.
  Future<void> _ensureReady() async {
    if (_ready) return;
    _tts.setStartHandler(() {
      final started = _speechStarted;
      if (started != null && !started.isCompleted) started.complete();
    });
    if (await _tts.setLanguage('vi-VN') != 1) {
      throw StateError('TTS tiếng Việt không khả dụng');
    }
    await _tts.awaitSpeakCompletion(true);
    _ready = true;
  }

  /// Đọc văn bản bằng TTS tiếng Việt của điện thoại.
  @override
  Future<void> speak(String text) async {
    final clip = voiceClips[text];
    if (clip != null) {
      final started = _speechStarted;
      if (started != null && !started.isCompleted) started.complete();
      return _playSource(AssetSource(clip));
    }
    final cancelled = Completer<void>();
    _cancelSpeech = cancelled;
    try {
      await _ensureReady().timeout(const Duration(seconds: 5));
      if (cancelled.isCompleted) return;
      Future<dynamic> say() => Future.any<dynamic>([
            _tts.speak(text),
            cancelled.future.then((_) => 1),
          ]).timeout(const Duration(minutes: 2));
      var result = await say();
      if (result != 1) {
        // Android có thể đã tắt engine; plugin vừa tạo lại nên phải đặt lại tiếng Việt.
        _ready = false;
        await _ensureReady().timeout(const Duration(seconds: 5));
        if (cancelled.isCompleted) return;
        result = await say();
      }
      if (result != 1) {
        throw StateError('Không thể đọc bằng TTS cục bộ');
      }
    } finally {
      if (identical(_cancelSpeech, cancelled)) _cancelSpeech = null;
    }
  }

  /// Phát âm thanh máy chủ và chờ kết thúc hoặc bị dừng.
  @override
  Future<void> play(Uint8List audio) async {
    if (!_isWav(audio) && !_isMp3(audio)) {
      throw const FormatException('Âm thanh máy chủ không hợp lệ');
    }
    await _playSource(BytesSource(audio,
        mimeType: _isWav(audio) ? 'audio/wav' : 'audio/mpeg'));
  }

  /// Phát thông báo ngắn đã đóng gói khi TTS cục bộ hỏng.
  @override
  Future<void> playSpeechFailure() =>
      _playSource(AssetSource('audio/tts-error.wav'));

  /// Âm báo không phụ thuộc kết nối hoặc dịch vụ tổng hợp giọng nói.
  @override
  Future<void> playSafetySignal() =>
      _playSource(AssetSource('audio/safety-alert.wav'));

  /// Hủy tổng hợp quá chậm; âm báo vẫn dùng được khi TTS hệ thống lỗi.
  @override
  Future<void> speakAlert(String text, Duration startTimeout) async {
    final generation = _outputGeneration;
    final started = Completer<void>();
    _speechStarted = started;
    final speech = speak(text);
    unawaited(speech.catchError((Object _) {}));
    try {
      await Future.any<void>([started.future, speech]).timeout(startTimeout);
      await speech;
    } catch (_) {
      if (generation != _outputGeneration) return;
      await stop();
      if (_outputGeneration == generation + 1) await playSafetySignal();
      rethrow;
    } finally {
      if (identical(_speechStarted, started)) _speechStarted = null;
    }
  }

  /// Thu lỗi bất đồng bộ và giới hạn chờ khi plugin mất sự kiện hoàn thành.
  Future<void> _playSource(Source source) async {
    final done = Completer<void>();
    _playDone = done;
    final subscription = _player.onPlayerStateChanged.listen((state) {
      if ((state == PlayerState.completed || state == PlayerState.stopped) &&
          !done.isCompleted) {
        done.complete();
      }
    }, onError: (Object error, StackTrace stack) {
      if (!done.isCompleted) done.completeError(error, stack);
    });
    final completion = done.future.timeout(const Duration(minutes: 2));
    unawaited(completion.catchError((Object _) {}));
    final errors = _player.eventStream.listen((_) {},
        onError: (Object error, StackTrace stack) {
      if (!done.isCompleted) done.completeError(error, stack);
    });
    try {
      await _player.play(source).timeout(const Duration(seconds: 10));
      await completion;
    } catch (error) {
      if (error is PlatformException) {
        final detail =
            '${error.code} ${error.message} ${error.details}'.toLowerCase();
        if (detail.contains('audiotrack') ||
            detail.contains('audio_track') ||
            detail.contains('audio_output') ||
            detail.contains('dead_object') ||
            detail.contains('audio device')) {
          throw AudioOutputException(error);
        }
      }
      if (error is TimeoutException) throw AudioOutputException(error);
      rethrow;
    } finally {
      await subscription.cancel();
      await errors.cancel();
      if (identical(_playDone, done)) _playDone = null;
    }
  }

  /// Dừng TTS điện thoại và âm thanh máy chủ đang phát.
  @override
  Future<void> stop() async {
    _outputGeneration++;
    final speech = _cancelSpeech;
    if (speech != null && !speech.isCompleted) speech.complete();
    final play = _playDone;
    if (play != null && !play.isCompleted) play.complete();
    await Future.wait([_tts.stop(), _player.stop()])
        .timeout(const Duration(seconds: 5));
  }
}

/// Header RIFF....WAVE: WAV; còn lại coi là MP3.
bool _isWav(Uint8List b) =>
    b.length >= 12 &&
    b[0] == 0x52 &&
    b[1] == 0x49 &&
    b[2] == 0x46 &&
    b[3] == 0x46 &&
    b[8] == 0x57 &&
    b[9] == 0x41 &&
    b[10] == 0x56 &&
    b[11] == 0x45;

/// Nhận diện ID3 hoặc frame MPEG trước khi gửi cho plugin.
bool _isMp3(Uint8List b) =>
    (b.length >= 3 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33) ||
    (b.length >= 2 && b[0] == 0xff && (b[1] & 0xe0) == 0xe0);
