import 'dart:typed_data';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/widgets.dart';

abstract class CameraManager {
  /// Mở camera để xem trước và chụp khung hình.
  Future<void> start();

  /// Hình camera trực tiếp; dùng chung camera với vòng gửi frame cho Safety.
  Widget preview();

  /// JPEG của khung hình hiện tại, null nếu camera chưa sẵn sàng/đang bận.
  Future<Uint8List?> capture();

  /// Hủy mở camera và giải phóng camera hiện tại.
  Future<void> stop();
}

// shortcut: takePicture đủ cho ~1-2 fps; cần fps cao thì chuyển sang startImageStream + nén JPEG.
class DeviceCameraManager implements CameraManager {
  int _generation = 0;
  Future<void>? _starting;
  final _live = ValueNotifier<CameraController?>(null);
  CameraController? get _controller => _live.value;

  /// Mở camera một lần, dùng chung kết quả nếu đang khởi tạo.
  @override
  Future<void> start() async {
    if (_controller != null) return;
    if (_starting != null) return _starting;
    _starting = _start();
    try {
      await _starting;
    } finally {
      _starting = null;
    }
  }

  /// Khởi tạo camera sau, bỏ kết quả nếu lượt mở đã bị hủy.
  Future<void> _start() async {
    final generation = ++_generation;
    final cameras = await availableCameras();
    if (generation != _generation || cameras.isEmpty) return;
    final back = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
      orElse: () => cameras.first,
    );
    final controller = CameraController(
      back,
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.jpeg,
    );
    await controller.initialize();
    if (generation != _generation) {
      await controller.dispose();
      return;
    }
    _live.value = controller;
  }

  /// Hiện camera dùng chung với bộ cảnh báo.
  @override
  Widget preview() => ValueListenableBuilder(
        valueListenable: _live,
        builder: (context, c, _) =>
            c == null ? const SizedBox.expand() : CameraPreview(c),
      );

  /// Đọc JPEG nếu camera sẵn sàng, rồi xóa ảnh tạm.
  @override
  Future<Uint8List?> capture() async {
    final c = _controller;
    if (c == null || !c.value.isInitialized || c.value.isTakingPicture) {
      return null;
    }
    final file = await c.takePicture();
    try {
      return await file.readAsBytes();
    } finally {
      // Xóa ảnh tạm sau khi đọc; chỉ giữ JPEG trong bộ nhớ.
      try {
        await File(file.path).delete();
      } on FileSystemException {/* Bỏ qua lỗi xóa ảnh tạm. */}
    }
  }

  /// Vô hiệu lượt mở đang chờ và đóng camera.
  @override
  Future<void> stop() async {
    _generation++;
    final c = _controller;
    _live.value = null;
    await c?.dispose();
  }
}
