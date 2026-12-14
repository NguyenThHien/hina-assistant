import 'dart:async';

const defaultDeviceAttempts = 2;
const defaultDeviceTimeout = Duration(seconds: 3);

class DeviceUnavailable implements Exception {
  const DeviceUnavailable(this.device);
  final String device;
  String get message => 'Không thể sử dụng $device. ${switch (device) {
        'camera' =>
          'Hãy cấp quyền camera, đóng ứng dụng khác đang dùng camera rồi bấm Kiểm tra lại.',
        'micro' =>
          'Hãy cấp quyền micro, kết thúc cuộc gọi hoặc ứng dụng đang thu âm rồi bấm Kiểm tra lại.',
        _ =>
          'Hãy kiểm tra âm lượng và giọng đọc tiếng Việt trên thiết bị rồi bấm Kiểm tra lại.'
      }}';
}

/// Thu hồi lần mở lỗi trước khi thử lại, không giữ tài nguyên của lần quá hạn.
Future<void> recoverDevice(String name, Future<void> Function() open,
    {Future<void> Function()? release,
    int attempts = defaultDeviceAttempts,
    Duration timeout = defaultDeviceTimeout}) async {
  for (var attempt = 0; attempt < attempts; attempt++) {
    try {
      await open().timeout(timeout);
      return;
    } catch (_) {
      try {
        await release?.call().timeout(timeout);
      } catch (_) {}
    }
  }
  throw DeviceUnavailable(name);
}
