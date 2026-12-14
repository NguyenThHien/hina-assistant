import 'dart:typed_data';

/// Kiểm tra thiết bị thật mà không tạo yêu cầu AI hoặc phiên hỗ trợ.
abstract interface class DeviceProbe {
  Future<void> check();
}

/// Mẫu PCM lấy từ micro thật để kiểm tra đầu vào khi kích hoạt phiên.
abstract interface class AudioDeviceProbe {
  Uint8List? get testAudio;
}
