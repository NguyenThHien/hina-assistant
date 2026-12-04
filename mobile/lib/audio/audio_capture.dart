import 'dart:typed_data';

abstract class AudioCapture {
  /// Bắt đầu thu âm câu hỏi từ micro.
  Future<void> start({bool fromVoice = false});

  /// Dừng và trả về PCM16 mono 16 kHz đã thu (rỗng nếu chưa có gì).
  Future<Uint8List> stop();
}
