/// Lỗi kết nối đã chuyển thành thông báo an toàn bằng tiếng Việt.
class NetworkFailure implements Exception {
  const NetworkFailure(this.code, this.message);
  final String code;
  final String message;

  @override
  String toString() => message;
}
