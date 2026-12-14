import 'dart:typed_data';

abstract class AudioCapture {
  /// Trả mẫu từ micro thật, không làm mất câu người dùng đang thu.
  Future<Uint8List> validationSample({int minimumBytes = 320});

  /// Bắt đầu thu âm câu hỏi từ micro.
  Future<void> start({bool fromVoice = false});

  /// Lượt vừa dừng có nghe thấy tiếng nói hay chỉ toàn im lặng.
  bool get heardSpeech;

  /// Dừng và trả về PCM16 mono 16 kHz đã thu (rỗng nếu chưa có gì).
  Future<Uint8List> stop();
}
