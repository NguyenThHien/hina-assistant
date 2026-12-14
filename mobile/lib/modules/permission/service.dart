import 'package:permission_handler/permission_handler.dart';

enum PermissionResult { granted, denied, permanentlyDenied }

/// Quyền app cần. Không xin "Thông báo": app không gửi thông báo.
enum AppPermission { microphone, camera }

abstract class Permissions {
  /// Kiểm tra camera + micro, không hiện popup.
  Future<PermissionResult> check();

  /// Hiện popup hệ thống cho quyền còn thiếu.
  Future<PermissionResult> request();

  /// Trạng thái/xin từng quyền riêng (màn Cấp quyền).
  Future<PermissionResult> statusOf(AppPermission p);

  /// Xin một quyền; quyền bị chặn cần bật trong Cài đặt.
  Future<PermissionResult> requestOf(AppPermission p);

  /// Mở trang cài đặt quyền của ứng dụng.
  Future<void> openSettings();
}

class DevicePermissions implements Permissions {
  static const _all = [Permission.microphone, Permission.camera];

  /// Đổi quyền ứng dụng sang quyền hệ điều hành.
  static Permission _of(AppPermission p) => switch (p) {
        AppPermission.microphone => Permission.microphone,
        AppPermission.camera => Permission.camera,
      };

  /// Kiểm tra toàn bộ quyền camera và micro.
  @override
  Future<PermissionResult> check() async {
    final statuses = await Future.wait(_all.map((p) => p.status));
    return _combine(statuses);
  }

  /// Xin các quyền camera và micro còn thiếu.
  @override
  Future<PermissionResult> request() async {
    final results = await _all.request();
    return _combine(results.values);
  }

  /// Đọc trạng thái của một quyền hệ thống.
  @override
  Future<PermissionResult> statusOf(AppPermission p) async =>
      _combine([await _of(p).status]);

  /// Xin một quyền; bị chặn vĩnh viễn thì cần hướng dẫn mở Cài đặt.
  @override
  Future<PermissionResult> requestOf(AppPermission p) async =>
      _combine([await _of(p).request()]);

  /// Mở trang cài đặt quyền của ứng dụng.
  @override
  Future<void> openSettings() async {
    await openAppSettings();
  }

  /// Gộp trạng thái quyền; ưu tiên báo quyền bị chặn.
  PermissionResult _combine(Iterable<PermissionStatus> statuses) {
    if (statuses.every((s) => s.isGranted)) return PermissionResult.granted;
    if (statuses.any((s) => s.isPermanentlyDenied)) {
      return PermissionResult.permanentlyDenied;
    }
    return PermissionResult.denied;
  }
}
