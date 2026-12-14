import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/shared/device/recovery.dart';

void main() {
  test('thử lại thiết bị và giải phóng lần mở thất bại', () async {
    var calls = 0;
    var released = 0;
    await recoverDevice('camera', () async {
      if (++calls == 1) throw StateError('không mở được');
    }, release: () async => released++, attempts: 2);
    expect(calls, 2);
    expect(released, 1);
  });

  test('thiết bị lỗi liên tục có giới hạn và thông báo tiếng Việt', () async {
    var calls = 0;
    await expectLater(
        recoverDevice('micro', () async {
          calls++;
          throw StateError('không mở được');
        }, attempts: 2),
        throwsA(isA<DeviceUnavailable>().having((error) => error.message,
            'thông báo', contains('Không thể sử dụng micro'))));
    expect(calls, 2);
  });
}
