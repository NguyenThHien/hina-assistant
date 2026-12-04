/// Phân biệt lúc bắt đầu nói và khoảng im lặng sau khi đã có tiếng nói.
class SpeechActivity {
  /// Ngưỡng kết thúc thấp hơn ngưỡng kích hoạt để giữ các âm cuối nhỏ.
  SpeechActivity({
    this.thresholdDb = -40,
    this.releaseMarginDb = 6,
    this.minSpeech = const Duration(milliseconds: 200),
    this.trailingSilence = const Duration(seconds: 1),
  });

  final double thresholdDb;
  final double releaseMarginDb;
  final Duration minSpeech;
  final Duration trailingSilence;
  Duration _loud = Duration.zero;
  Duration quiet = Duration.zero;
  bool hasSpeech = false;

  bool get ended => hasSpeech && quiet >= trailingSilence;
  Duration get detectedSpeech => _loud;

  /// Đặt lại bộ đếm; giữ dấu tiếng nói khi lượt thu bắt đầu từ VAD.
  void reset({bool hasSpeech = false}) {
    this.hasSpeech = hasSpeech;
    _loud = quiet = Duration.zero;
  }

  /// Tích lũy theo thời lượng PCM, không phụ thuộc tốc độ callback của thiết bị.
  void add(double db, Duration duration) {
    if (!hasSpeech) {
      _loud = db >= thresholdDb ? _loud + duration : Duration.zero;
      hasSpeech = _loud >= minSpeech;
    }
    quiet = hasSpeech && db < thresholdDb - releaseMarginDb
        ? quiet + duration
        : Duration.zero;
  }
}
