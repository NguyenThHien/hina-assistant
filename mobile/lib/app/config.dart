/// Địa chỉ server. Emulator Android thấy máy host qua 10.0.2.2.
/// Đổi khi chạy: flutter run --dart-define=HINA_SERVER=https://example.com
const serverUrl =
    String.fromEnvironment('HINA_SERVER', defaultValue: 'http://10.0.2.2:8000');

/// Cấu hình công khai khi dựng: flutter run --dart-define-from-file=.env.
/// Giá trị nằm trong APK; không đặt khóa API hoặc bí mật ở đây.
abstract final class AppConfig {
  static const _vadThreshold =
      String.fromEnvironment('HINA_VAD_THRESHOLD_DB', defaultValue: '-40');
  static final vadThresholdDb = double.tryParse(_vadThreshold) ?? -40;
  static const requestTimeoutSeconds =
      int.fromEnvironment('HINA_REQUEST_TIMEOUT_SECONDS', defaultValue: 120);
}
