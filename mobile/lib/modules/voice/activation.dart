abstract class VoiceActivation {
  /// Báo tiếng nói theo năng lượng âm thanh, không nhận diện từ khóa.
  Stream<void> get onWake;

  /// Bật phát hiện giọng nói cục bộ khi ứng dụng ở trước màn hình.
  Future<void> start();

  /// Ngừng phát hiện giọng nói kích hoạt phiên.
  Future<void> stop();
}

/// Bổ sung sự kiện kết thúc lượt nói trên cùng luồng micro.
abstract class UtteranceActivation implements VoiceActivation {
  /// Báo kết thúc khi đủ im lặng hoặc đã thu đủ thời lượng tối đa.
  Stream<void> get onSilence;

  /// Bịt tai trong lúc loa đang phát, để App không tự nghe tiếng mình.
  void mute(bool muted);
}
