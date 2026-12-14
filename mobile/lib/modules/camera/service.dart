import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:hina_mobile/modules/camera/model.dart';
import 'package:hina_mobile/shared/device/probe.dart';

abstract class CameraManager {
  /// Mở camera để xem trước và chụp khung hình.
  Future<void> start();

  /// Camera trực tiếp dùng chung với luồng gửi ảnh Safety.
  Widget preview();

  /// JPEG mới nhất trong bộ nhớ, null nếu camera chưa sẵn sàng.
  Future<Uint8List?> capture();

  /// Hủy mở camera và giải phóng camera hiện tại.
  Future<void> stop();
}

abstract interface class CameraFrameSource {
  DateTime? get capturedAt;
}

class DeviceCameraManager
    implements CameraManager, CameraFrameSource, DeviceProbe {
  int _generation = 0;
  Future<void>? _starting;
  final _live = ValueNotifier<CameraController?>(null);
  final _frames = CameraFrameBuffer();
  Object? _streamError;
  Completer<void>? _firstFrame;
  DateTime? _capturedAt;

  @override
  DateTime? get capturedAt => _capturedAt;

  /// Chỉ hoàn tất khi đã có ảnh đầu tiên, để kích hoạt không đọc ảnh rỗng.
  @override
  Future<void> start() async {
    if (_starting != null) return _starting;
    if (_live.value != null) return;
    final starting = _start();
    _starting = starting;
    try {
      await starting;
    } finally {
      if (identical(_starting, starting)) _starting = null;
    }
  }

  /// Mở luồng ảnh và bỏ kết quả nếu người dùng đã hủy.
  Future<void> _start() async {
    final generation = ++_generation;
    final cameras = await availableCameras();
    if (generation != _generation) return;
    if (cameras.isEmpty) {
      throw StateError('Không tìm thấy camera trên thiết bị.');
    }
    final back = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
      orElse: () => cameras.first,
    );
    final controller = CameraController(
      back,
      ResolutionPreset.high, // 720p: chữ trên nhãn đủ lớn để đọc
      enableAudio: false,
      fps: 30, // hình xem trực tiếp; ảnh gửi đi được giãn ở CameraFrameBuffer
      imageFormatGroup:
          Platform.isIOS ? ImageFormatGroup.bgra8888 : ImageFormatGroup.yuv420,
    );
    final ready = Completer<void>();
    _firstFrame = ready;
    _streamError = null;
    _frames.clear();
    try {
      await controller.initialize();
      if (generation != _generation) return;
      await controller.startImageStream((image) {
        final receivedAt = DateTime.now();
        if (generation != _generation || !_frames.wants(receivedAt)) return;
        final orientation = switch (controller.value.deviceOrientation) {
          DeviceOrientation.portraitUp => 0,
          DeviceOrientation.landscapeLeft => 90,
          DeviceOrientation.portraitDown => 180,
          DeviceOrientation.landscapeRight => 270,
        };
        final rotation = (back.sensorOrientation +
                (back.lensDirection == CameraLensDirection.front
                    ? orientation
                    : -orientation) +
                360) %
            360;
        final frame = CameraFrame(
          width: image.width,
          height: image.height,
          format: image.format.group,
          rotation: rotation,
          planes: image.planes
              .map((p) => CameraPlane(
                    Uint8List.fromList(p.bytes),
                    p.bytesPerRow,
                    p.bytesPerPixel ??
                        (image.format.group == ImageFormatGroup.bgra8888
                            ? 4
                            : 1),
                  ))
              .toList(),
        );
        unawaited(_accept(frame, receivedAt, generation, ready));
      });
      if (generation != _generation) return;
      _live.value = controller;
      await ready.future.timeout(const Duration(seconds: 3), onTimeout: () {
        throw StateError(
            'Camera chưa cung cấp được khung hình. Vui lòng thử lại.');
      });
      if (generation == _generation && _streamError != null) {
        throw StateError('Không đọc được ảnh camera: $_streamError');
      }
    } catch (_) {
      if (generation == _generation) {
        _generation++;
        _frames.clear();
      }
      if (identical(_live.value, controller)) _live.value = null;
      rethrow;
    } finally {
      if (generation != _generation || !identical(_live.value, controller)) {
        await controller.dispose();
      }
      if (identical(_firstFrame, ready)) _firstFrame = null;
    }
  }

  /// Giữ thời điểm nhận ảnh gốc, không thay bằng thời điểm nén xong.
  Future<void> _accept(CameraFrame frame, DateTime receivedAt, int generation,
      Completer<void> ready) async {
    try {
      await _frames.add(frame, receivedAt);
      if (generation != _generation) return;
      _streamError = null;
      if (!ready.isCompleted) ready.complete();
    } catch (error) {
      if (generation != _generation) return;
      _streamError = error;
      if (!ready.isCompleted) ready.complete();
    }
  }

  /// Hiện camera dùng chung với bộ cảnh báo.
  @override
  Widget preview() => ValueListenableBuilder(
        valueListenable: _live,
        builder: (context, c, _) =>
            c == null ? const SizedBox.expand() : CameraPreview(c),
      );

  /// Đọc ảnh mới nhất; không chụp ảnh tĩnh hoặc tạo tệp tạm.
  @override
  Future<Uint8List?> capture() async {
    if (_streamError != null) {
      throw StateError('Không đọc được ảnh camera: $_streamError');
    }
    _capturedAt = _frames.capturedAt;
    return _frames.jpeg;
  }

  /// Kiểm tra camera, chỉ đóng nếu lần kiểm tra này tự mở camera.
  @override
  Future<void> check() async {
    final openedForCheck = _live.value == null && _starting == null;
    try {
      await start();
      final jpeg = await capture();
      final at = capturedAt;
      if (jpeg == null ||
          at == null ||
          DateTime.now().difference(at) > const Duration(seconds: 1)) {
        throw StateError('Camera chưa cung cấp được khung hình mới.');
      }
    } finally {
      if (openedForCheck) await stop();
    }
  }

  /// Hủy ảnh đang nén trước khi giải phóng camera.
  @override
  Future<void> stop() async {
    _generation++;
    _frames.clear();
    _capturedAt = null;
    _streamError = null;
    final ready = _firstFrame;
    if (ready != null && !ready.isCompleted) ready.complete();
    final starting = _starting;
    final c = _live.value;
    _live.value = null;
    if (starting != null) {
      try {
        await starting;
      } catch (_) {
        // Lỗi khởi tạo đã được trả về cho bên gọi start.
      }
    } else {
      await c?.dispose();
    }
  }
}
