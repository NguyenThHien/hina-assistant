/// Chỉ chứa ngưỡng công khai do server gửi, không nhận khóa hoặc địa chỉ API bí mật.
class RuntimePolicy {
  Map<String, dynamic> _values = {};

  /// Thay cấu hình theo phiên; bỏ giá trị sai kiểu tại các hàm đọc.
  void update(Map<String, dynamic> values) {
    _values = Map.of(values);
  }

  /// Chuyển giây sang Duration và giữ mặc định nếu dữ liệu không hợp lệ.
  Duration duration(String key, Duration fallback) {
    final value = _values[key];
    if (value is! num || !value.isFinite || value <= 0) return fallback;
    return Duration(
        microseconds: (value * Duration.microsecondsPerSecond).round());
  }

  /// Chỉ nhận số hữu hạn, dương cho giới hạn và ngưỡng phía app.
  double number(String key, double fallback) {
    final value = _values[key];
    return value is num && value.isFinite && value > 0
        ? value.toDouble()
        : fallback;
  }

  /// Số lượt thử lại có thể bằng không để vô hiệu hóa retry.
  int count(String key, int fallback) {
    final value = _values[key];
    return value is num &&
            value.isFinite &&
            value >= 0 &&
            value == value.round()
        ? value.toInt()
        : fallback;
  }

  /// Chỉ áp dụng lịch chờ khi toàn bộ phần tử hợp lệ; danh sách rỗng tắt retry.
  List<Duration> durations(String key, List<Duration> fallback) {
    final values = _values[key];
    if (values is! List ||
        values.any((v) => v is! num || !v.isFinite || v < 0)) {
      return fallback;
    }
    return values
        .map((v) => Duration(
            microseconds:
                ((v as num) * Duration.microsecondsPerSecond).round()))
        .toList();
  }
}
