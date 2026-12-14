import 'package:flutter/services.dart';

abstract interface class DeviceConnectivity {
  Stream<bool> get changes;
  Future<bool?> check();
}

class AndroidDeviceConnectivity implements DeviceConnectivity {
  const AndroidDeviceConnectivity();
  static const _status = MethodChannel('hina/connectivity');
  static const _events = EventChannel('hina/connectivity_changes');

  /// Đọc trạng thái mạng hệ điều hành trước khi gọi máy chủ.
  @override
  Future<bool?> check() async {
    try {
      return await _status.invokeMethod<bool>('check');
    } catch (_) {
      return null;
    }
  }

  /// Nhận thay đổi mạng độc lập với WebSocket và các yêu cầu AI.
  @override
  Stream<bool> get changes => _events
      .receiveBroadcastStream()
      .where((value) => value is bool)
      .cast<bool>();
}
