import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/camera/service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/camera');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('camera absence reports a Vietnamese activation error', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => []);
    final camera = DeviceCameraManager();
    await expectLater(
        camera.start(),
        throwsA(isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('Không tìm thấy camera'),
        )));
    expect(await camera.capture(), isNull);
    await camera.stop();
  });

  test('stop cancels pending device enumeration without starting a camera',
      () async {
    final cameras = Completer<List<Map<String, Object>>>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) => cameras.future);
    final camera = DeviceCameraManager();
    final starting = camera.start();
    final stopping = camera.stop();
    cameras.complete([
      {'name': 'rear', 'lensFacing': 'back', 'sensorOrientation': 90}
    ]);
    await starting;
    await stopping;
    expect(await camera.capture(), isNull);
    expect(camera.capturedAt, isNull);
  });
}
