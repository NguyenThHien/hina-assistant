import 'dart:async';
import 'dart:typed_data';

import 'package:hina_mobile/audio/audio_playback.dart';

/// Ưu tiên cảnh báo nguy hiểm, lặp [dangerRepeats] lần rồi đọc nội dung chờ.
class SpeechQueue {
  /// Cấu hình số lần cảnh báo và giới hạn hàng đợi.
  SpeechQueue(
    this._playback, {
    this.dangerRepeats = 3,
    this.repeatGap = const Duration(milliseconds: 1500),
    this.maxPending = 8,
    this.maxSpeechChars = 1000,
  }) : assert(maxSpeechChars >= 2);

  final AudioPlayback _playback;
  final int dangerRepeats;
  final Duration repeatGap;
  final int maxPending;

  /// Giới hạn ký tự mỗi lần đọc theo mức TTS của hệ điều hành.
  final int maxSpeechChars;

  final _messages = <String>[];
  final _results = <(String, Uint8List?)>[];
  String? _danger;
  String? _warning;
  bool _dangerPlaying = false;
  int _generation = 0;
  int _clearGeneration = 0;
  bool _speaking = false;
  bool _scheduled = false;

  /// Loa đang đọc: lúc này mic nghe cả tiếng Hina nên không kích hoạt bằng giọng nói.
  bool get isSpeaking => _speaking || _scheduled;

  /// Ngắt lời đang đọc, đọc cảnh báo mới ngay và lặp lại.
  void danger(String text) {
    if (text.isEmpty) return;
    _generation++;
    _danger = text;
    unawaited(_playback.stop());
    _schedule();
  }

  /// Giữ thứ tự trả lời; phát [audio], lỗi thì đọc [text] bằng TTS cục bộ.
  void result(String text, {Uint8List? audio}) {
    if (text.isEmpty) return;
    _messages.clear();
    if (_results.length >= maxPending) _results.removeAt(0);
    _results.add((text, audio));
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
    _generation++;
    _clearGeneration++;
    _results.clear();
    _danger = null;
    _warning = null;
    _messages.clear();
    await _playback.stop();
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
    try {
      while (true) {
        final danger = _danger;
        if (danger != null) {
          _dangerPlaying = true;
          _danger = null;
          final generation = _generation;
          for (var i = 0; i < dangerRepeats; i++) {
            if (generation != _generation) break;
            if (i > 0) {
              await Future<void>.delayed(repeatGap);
              if (generation != _generation) break;
            }
            await _playback.speak(danger);
          }
          _dangerPlaying = false;
          continue;
        }
        final warning = _warning;
        if (warning != null) {
          _warning = null;
          await _playback.speak(warning);
          continue;
        }
        if (_results.isNotEmpty) {
          final (text, audio) = _results.removeAt(0);
          final generation = _generation;
          final clearGeneration = _clearGeneration;
          await _sayResult(text, audio);
          if (generation != _generation &&
              clearGeneration == _clearGeneration) {
            // Phát lại câu trả lời sau cảnh báo vì dừng phát làm mất vị trí đọc.
            if (_results.length >= maxPending) _results.removeLast();
            _results.insert(0, (text, audio));
          }
          continue;
        }
        if (_messages.isEmpty) break;
        await _playback.speak(_messages.removeAt(0));
      }
    } finally {
      _speaking = false;
    }
  }

  /// Ngắt câu hiện tại để đọc cảnh báo một lần.
  void warning(String text) {
    if (text.isEmpty) return;
    _warning = text;
    if (!_dangerPlaying && _danger == null) {
      _generation++;
      unawaited(_playback.stop());
    }
    _schedule();
  }

  /// Phát âm thanh kết quả; lỗi thì đọc bằng TTS cục bộ.
  Future<void> _sayResult(String text, Uint8List? audio) async {
    final generation = _generation;
    if (audio == null || audio.isEmpty) return _speakText(text, generation);
    try {
      await _playback.play(audio);
    } on Exception {
      if (generation == _generation) await _speakText(text, generation);
    }
  }

  /// Chia văn bản theo giới hạn TTS, dừng khi lượt đọc bị hủy.
  Future<void> _speakText(String text, int generation) async {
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
      await _playback.speak(text.substring(offset, end));
      offset = end;
    }
  }
}
