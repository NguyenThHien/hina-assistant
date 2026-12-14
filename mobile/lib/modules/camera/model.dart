import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

class CameraPlane {
  const CameraPlane(this.bytes, this.rowStride, this.pixelStride);

  final Uint8List bytes;
  final int rowStride;
  final int pixelStride;
}

class CameraFrame {
  const CameraFrame({
    required this.width,
    required this.height,
    required this.format,
    required this.planes,
    this.rotation = 0,
  });

  final int width;
  final int height;
  final ImageFormatGroup format;
  final List<CameraPlane> planes;
  final int rotation;
}

/// Đổi các mặt phẳng có stride riêng thành ảnh RGB đúng chiều.
img.Image cameraFrameToRgb(CameraFrame frame) {
  img.Image image;
  if (frame.format == ImageFormatGroup.jpeg) {
    image = img.decodeJpg(frame.planes.first.bytes) ??
        (throw const FormatException('Ảnh JPEG camera không hợp lệ.'));
  } else {
    image = img.Image(width: frame.width, height: frame.height);
    final planes = frame.planes;
    for (var y = 0; y < frame.height; y++) {
      for (var x = 0; x < frame.width; x++) {
        if (frame.format == ImageFormatGroup.bgra8888) {
          final offset = y * planes[0].rowStride + x * planes[0].pixelStride;
          final bytes = planes[0].bytes;
          image.setPixelRgb(
              x, y, bytes[offset + 2], bytes[offset + 1], bytes[offset]);
        } else if (frame.format == ImageFormatGroup.yuv420 &&
            planes.length == 3) {
          final luminance = planes[0]
              .bytes[y * planes[0].rowStride + x * planes[0].pixelStride];
          final u = planes[1].bytes[(y ~/ 2) * planes[1].rowStride +
                  (x ~/ 2) * planes[1].pixelStride] -
              128;
          final v = planes[2].bytes[(y ~/ 2) * planes[2].rowStride +
                  (x ~/ 2) * planes[2].pixelStride] -
              128;
          final luma = 1.164383 * (luminance - 16);
          image.setPixelRgb(
            x,
            y,
            (luma + 1.596027 * v).round().clamp(0, 255),
            (luma - 0.391762 * u - 0.812968 * v).round().clamp(0, 255),
            (luma + 2.017232 * u).round().clamp(0, 255),
          );
        } else {
          throw const FormatException('Định dạng camera chưa được hỗ trợ.');
        }
      }
    }
  }
  return frame.rotation == 0
      ? image
      : img.copyRotate(image, angle: frame.rotation);
}

/// Nén trong isolate; không ghi khung hình ra đĩa.
Uint8List encodeCameraFrame(CameraFrame frame) =>
    img.encodeJpg(cameraFrameToRgb(frame), quality: 75);

class CameraFrameBuffer {
  CameraFrameBuffer({Future<Uint8List> Function(CameraFrame)? encode})
      : _encode = encode ?? ((frame) => compute(encodeCameraFrame, frame));

  final Future<Uint8List> Function(CameraFrame) _encode;
  int _generation = 0;
  bool _busy = false;

  /// Nén ảnh tốn CPU nên chỉ lấy vài hình mỗi giây, không theo nhịp xem trực tiếp.
  static const interval = Duration(milliseconds: 200);

  bool wants(DateTime at) =>
      !_busy && (capturedAt == null || at.difference(capturedAt!) >= interval);
  Uint8List? jpeg;
  DateTime? capturedAt;

  /// Chỉ nén một ảnh; bỏ ảnh đến khi isolate đang bận.
  Future<void> add(CameraFrame frame, DateTime receivedAt) async {
    if (_busy) return;
    _busy = true;
    final generation = _generation;
    try {
      final result = await _encode(frame);
      if (generation != _generation) return;
      jpeg = result;
      capturedAt = receivedAt;
    } finally {
      _busy = false;
    }
  }

  /// Vô hiệu ảnh đang nén khi camera đóng hoặc được mở lại.
  void clear() {
    _generation++;
    jpeg = null;
    capturedAt = null;
  }
}
