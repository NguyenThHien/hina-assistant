import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/camera/model.dart';
import 'package:image/image.dart' as img;

void main() {
  test('BGRA respects row and pixel strides and rotates clockwise', () {
    final rgb = cameraFrameToRgb(CameraFrame(
      width: 1,
      height: 2,
      format: ImageFormatGroup.bgra8888,
      rotation: 90,
      planes: [
        CameraPlane(
            Uint8List.fromList([
              0,
              0,
              255,
              255,
              99,
              99,
              99,
              99,
              255,
              0,
              0,
              255,
              99,
              99,
              99,
              99,
            ]),
            8,
            4),
      ],
    ));
    expect(rgb.width, 2);
    expect(rgb.height, 1);
    expect(rgb.getPixel(0, 0).b, 255);
    expect(rgb.getPixel(1, 0).r, 255);
  });

  test('YUV respects separate row and chroma pixel strides', () {
    final rgb = cameraFrameToRgb(CameraFrame(
      width: 2,
      height: 2,
      format: ImageFormatGroup.yuv420,
      planes: [
        CameraPlane(Uint8List.fromList([16, 235, 99, 235, 16, 99]), 3, 1),
        CameraPlane(Uint8List.fromList([128, 99]), 2, 2),
        CameraPlane(Uint8List.fromList([128, 99, 99]), 3, 2),
      ],
    ));
    expect(rgb.getPixel(0, 0).r, 0);
    expect(rgb.getPixel(1, 0).r, 255);
    expect(rgb.getPixel(0, 1).r, 255);
    expect(rgb.getPixel(1, 1).r, 0);
  });

  test('JPEG output decodes and preserves rotated dimensions', () {
    final input = img.Image(width: 8, height: 4);
    img.fill(input, color: img.ColorRgb8(255, 0, 0));
    final jpeg = encodeCameraFrame(CameraFrame(
      width: 8,
      height: 4,
      format: ImageFormatGroup.jpeg,
      rotation: 90,
      planes: [CameraPlane(img.encodeJpg(input), 8, 1)],
    ));
    final output = img.decodeJpg(jpeg)!;
    expect(output.width, 4);
    expect(output.height, 8);
    expect(output.getPixel(0, 0).r, greaterThan(240));
    expect(output.getPixel(0, 0).b, lessThan(15));
  });

  test('latest frame keeps capture time, drops busy work and cancels on clear',
      () async {
    var result = Completer<Uint8List>();
    var calls = 0;
    final buffer = CameraFrameBuffer(encode: (_) {
      calls++;
      return result.future;
    });
    final frame = CameraFrame(
      width: 1,
      height: 1,
      format: ImageFormatGroup.jpeg,
      planes: [
        CameraPlane(Uint8List.fromList([1]), 1, 1)
      ],
    );
    final firstAt = DateTime.utc(2026, 12, 13);
    final first = buffer.add(frame, firstAt);
    await buffer.add(frame, firstAt.add(const Duration(milliseconds: 1)));
    expect(calls, 1);
    result.complete(Uint8List.fromList([10]));
    await first;
    expect(buffer.jpeg, [10]);
    expect(buffer.capturedAt, firstAt);

    result = Completer<Uint8List>();
    final pending = buffer.add(frame, firstAt.add(const Duration(seconds: 1)));
    buffer.clear();
    result.complete(Uint8List.fromList([20]));
    await pending;
    expect(buffer.jpeg, isNull);
    expect(buffer.capturedAt, isNull);
  });

  test('xem trực tiếp 30 hình nhưng chỉ nén để gửi vài hình mỗi giây',
      () async {
    final buffer = CameraFrameBuffer(encode: (_) async => Uint8List(1));
    const frame = CameraFrame(
        width: 1, height: 1, format: ImageFormatGroup.yuv420, planes: []);
    final at = DateTime(2026);
    expect(buffer.wants(at), isTrue);
    await buffer.add(frame, at);
    expect(buffer.wants(at.add(const Duration(milliseconds: 33))), isFalse);
    expect(buffer.wants(at.add(const Duration(milliseconds: 200))), isTrue);
  });
}
