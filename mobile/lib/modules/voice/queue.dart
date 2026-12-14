import 'dart:async';
import 'dart:typed_data';

import 'package:hina_mobile/modules/voice/playback.dart';

class _AlertSpeech {
  const _AlertSpeech(this.text, this.isValid, this.onStarted);
  final String text;
  final bool Function()? isValid;
  final void Function()? onStarted;
}

/// Ưu tiên cảnh báo nguy hiểm, lặp [dangerRepeats] lần rồi đọc nội dung chờ.
class SpeechQueue {
  /// Cấu hình số lần cảnh báo và giới hạn hàng đợi.
  SpeechQueue(
    this._playback, {
    this.dangerRepeats = 3,
    this.repeatGap = const Duration(milliseconds: 1500),
    this.maxPending = 8,
    this.maxSpeechChars = 1000,
    this.onFailure,
    this.onSpeaking,
    this.alertStartTimeout = const Duration(milliseconds: 500),
  }) : assert(maxSpeechChars >= 2);

  final AudioPlayback _playback;
  Duration alertStartTimeout;

  /// Báo lúc loa bắt đầu và ngừng phát.
  final void Function(bool speaking)? onSpeaking;
  final Future<void> Function(
      String text, bool output, bool Function() isCurrent)? onFailure;
  final int dangerRepeats;
  final Duration repeatGap;
  final int maxPending;

  /// Giới hạn ký tự mỗi lần đọc theo mức TTS của hệ điều hành.
  final int maxSpeechChars;

  final _messages = <String>[];
  final _results =
      <(String, Uint8List?, Future<String?> Function()?, bool Function()?)>[];
  _AlertSpeech? _danger;
  _AlertSpeech? _warning;
  bool _dangerPlaying = false;
  int _generation = 0;
  Completer<void> _interrupted = Completer<void>();
  int _clearGeneration = 0;
  bool _speaking = false;
  bool _scheduled = false;
  Completer<void>? _idle;

  /// Giải phóng lượt chờ ngay khi cảnh báo hoặc hủy ngắt lời.
  void _interrupt() {
    _generation++;
    _interrupted.complete();
    _interrupted = Completer<void>();
  }

  /// Không để mạng, rung hay plugin giữ cảnh báo nguy hiểm.
  Future<T?> _untilInterrupted<T>(Future<T> task, int generation) {
    if (generation != _generation) return Future<T?>.value();
    return Future.any<T?>([task, _interrupted.future.then<T?>((_) => null)]);
  }

  /// Chờ phát xong cả lời đọc và cảnh báo trước khi bật lại micro.
  Future<void> get whenIdle =>
      isSpeaking ? (_idle ??= Completer<void>()).future : Future<void>.value();

  /// Loa đang đọc: lúc này mic nghe cả tiếng Hina nên không kích hoạt bằng giọng nói.
  bool get isSpeaking => _speaking || _scheduled;

  /// Ngắt lời đang đọc, đọc cảnh báo mới ngay và lặp lại.
  void danger(String text,
      {bool Function()? isValid, void Function()? onStarted}) {
    if (text.isEmpty) return;
    _interrupt();
    _danger = _AlertSpeech(text, isValid, onStarted);
    unawaited(_stopSafely());
    _schedule();
  }

  /// Giữ thứ tự trả lời; phát [audio], lỗi thì đọc [text] bằng TTS cục bộ.
  void result(String text,
      {Uint8List? audio,
      Future<String?> Function()? recover,
      bool Function()? isValid}) {
    if (text.isEmpty) return;
    _messages.clear();
    if (_results.length >= maxPending) _results.removeAt(0);
    _results.add((text, audio, recover, isValid));
    _schedule();
  }

  /// Thông báo trạng thái, đọc theo thứ tự; giữ tối đa [maxPending] câu.
  void announce(String text) {
    if (text.isEmpty) return;
    if (_messages.length >= maxPending) _messages.removeAt(0);
    _messages.add(text);
    _schedule();
  }

  /// Bỏ mọi câu chưa đọc và ngắt lời đang đọc.
  Future<void> clear() async {
    _interrupt();
    _clearGeneration++;
    _results.clear();
    _danger = null;
    _warning = null;
    _messages.clear();
    await _stopSafely();
  }

  /// Thu hồi cảnh báo đã hết hiệu lực và giữ phản hồi nghiệp vụ đang chờ.
  Future<void> cancelAlert() async {
    _danger = null;
    _warning = null;
    _interrupt();
    await _stopSafely();
  }

  /// Ngắt lời đang đọc rồi đọc đúng [text] một lần (dùng cho lời kết thúc phiên).
  Future<void> sayNow(String text) async {
    await clear();
    announce(text);
  }

  /// Hẹn xử lý hàng đợi khi chưa có lượt đọc đang chạy.
  void _schedule() {
    if (_speaking || _scheduled) return;
    _scheduled = true;
    Future<void>.microtask(() {
      _scheduled = false;
      unawaited(_pump());
    });
  }

  /// Đọc theo ưu tiên: nguy hiểm, cảnh báo, kết quả, trạng thái.
  Future<void> _pump() async {
    if (_speaking) return;
    _speaking = true;
    onSpeaking?.call(true);
    try {
      while (true) {
        final danger = _danger;
        if (danger != null) {
          _dangerPlaying = true;
          _danger = null;
          if (danger.isValid?.call() == false) {
            _dangerPlaying = false;
            continue;
          }
          danger.onStarted?.call();
          final generation = _generation;
          for (var i = 0; i < dangerRepeats; i++) {
            if (generation != _generation || danger.isValid?.call() == false) {
              break;
            }
            if (i > 0) {
              await Future<void>.delayed(repeatGap);
              if (generation != _generation) break;
            }
            final playback = _playback;
            if (playback is SafetyPlayback) {
              try {
                await _untilInterrupted(
                    (playback as SafetyPlayback).playSafetySignal(),
                    generation);
              } catch (_) {}
            }
            await _speakText(danger.text, generation, alert: true);
          }
          _dangerPlaying = false;
          continue;
        }
        final warning = _warning;
        if (warning != null) {
          _warning = null;
          if (warning.isValid?.call() == false) continue;
          warning.onStarted?.call();
          await _speakText(warning.text, _generation, alert: true);
          continue;
        }
        if (_results.isNotEmpty) {
          final (text, audio, recover, isValid) = _results.removeAt(0);
          if (isValid != null && !isValid()) continue;
          final generation = _generation;
          final clearGeneration = _clearGeneration;
          await _sayResult(text, audio, recover);
          if (generation != _generation &&
              clearGeneration == _clearGeneration) {
            // Phát lại câu trả lời sau cảnh báo vì dừng phát làm mất vị trí đọc.
            if (_results.length >= maxPending) _results.removeLast();
            _results.insert(0, (text, audio, recover, isValid));
          }
          continue;
        }
        if (_messages.isEmpty) break;
        await _speakText(_messages.removeAt(0), _generation);
      }
    } finally {
      _speaking = false;
      onSpeaking?.call(false);
      _idle?.complete();
      _idle = null;
    }
  }

  /// Ngắt câu hiện tại để đọc cảnh báo một lần.
  void warning(String text,
      {bool Function()? isValid, void Function()? onStarted}) {
    if (text.isEmpty) return;
    _warning = _AlertSpeech(text, isValid, onStarted);
    if (!_dangerPlaying && _danger == null) {
      _interrupt();
      unawaited(_stopSafely());
    }
    _schedule();
  }

  /// Phát âm thanh kết quả; lỗi thì đọc bằng TTS cục bộ.
  Future<void> _sayResult(String text, Uint8List? audio,
      Future<String?> Function()? recover) async {
    final generation = _generation;
    if (audio == null) return _speakText(text, generation);
    try {
      await _untilInterrupted(_playback.play(audio), generation);
    } catch (error) {
      if (generation != _generation) return;
      await _untilInterrupted(_stopSafely(), generation);
      if (generation != _generation) return;
      if (error is AudioOutputException) {
        final failure = onFailure;
        if (failure != null) {
          await _untilInterrupted(
              failure(text, true, () => generation == _generation), generation);
        }
        return;
      }
      final fallback = recover == null
          ? null
          : await _untilInterrupted(recover(), generation);
      if (generation == _generation) {
        await _speakText(fallback ?? text, generation);
      }
    }
  }

  /// Dừng thiết bị mà không làm kẹt hàng đợi.
  Future<void> _stopSafely() async {
    try {
      await _playback.stop();
    } catch (_) {}
  }

  /// Chia văn bản theo giới hạn TTS, dừng khi lượt đọc bị hủy.
  Future<void> _speakText(String text, int generation,
      {bool alert = false}) async {
    for (var offset = 0; offset < text.length;) {
      if (generation != _generation) return;
      var end = offset + maxSpeechChars;
      if (end > text.length) end = text.length;
      // Không tách đôi cặp mã UTF-16 khi chia đoạn qua biểu tượng cảm xúc.
      if (end < text.length &&
          text.codeUnitAt(end - 1) >= 0xD800 &&
          text.codeUnitAt(end - 1) <= 0xDBFF &&
          text.codeUnitAt(end) >= 0xDC00 &&
          text.codeUnitAt(end) <= 0xDFFF) {
        end--;
      }
      try {
        final playback = _playback;
        await _untilInterrupted(
            alert && playback is SafetyPlayback
                ? (playback as SafetyPlayback)
                    .speakAlert(text.substring(offset, end), alertStartTimeout)
                : playback.speak(text.substring(offset, end)),
            generation);
      } catch (error) {
        if (generation != _generation) return;
        await _untilInterrupted(_stopSafely(), generation);
        if (generation != _generation) return;
        final failure = onFailure;
        if (failure != null) {
          await _untilInterrupted(
              failure(text, error is AudioOutputException,
                  () => generation == _generation),
              generation);
        }
        return;
      }
      offset = end;
    }
  }
}
