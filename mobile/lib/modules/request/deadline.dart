import 'dart:async';

/// Hạn phản hồi chỉ tính thời gian người dùng thật sự có thể nói.
class ResponseDeadline {
  ResponseDeadline(this.remaining, this.onTimeout) {
    resume();
  }
  Duration remaining;
  final void Function() onTimeout;
  final _elapsed = Stopwatch();
  Timer? _timer;
  bool _cancelled = false;

  /// Tạm dừng khi cảnh báo đang phát để không coi im lặng là quyết định.
  void pause() {
    if (!_elapsed.isRunning) return;
    _timer?.cancel();
    _elapsed.stop();
    remaining -= _elapsed.elapsed;
    _elapsed.reset();
  }

  /// Tiếp tục phần thời gian còn lại sau khi loa rảnh.
  void resume() {
    if (_cancelled || _elapsed.isRunning) return;
    _elapsed.start();
    _timer = Timer(remaining.isNegative ? Duration.zero : remaining, () {
      cancel();
      onTimeout();
    });
  }

  /// Thu hồi bộ đếm khi đã bắt đầu nói hoặc câu hỏi bị hủy.
  void cancel() {
    _cancelled = true;
    _timer?.cancel();
    _elapsed.stop();
  }
}
