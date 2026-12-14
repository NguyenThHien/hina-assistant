import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/voice/playback.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Android tắt giọng đọc thì nối lại và đọc tiếp bằng tiếng Việt',
      () async {
    var speaks = 0;
    var languages = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('flutter_tts');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setLanguage') languages++;
      // Plugin trả 0 đúng một lần khi phát hiện engine đã chết.
      if (call.method == 'speak') return ++speaks == 1 ? 0 : 1;
      return 1;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await TtsAudioPlayback().speak('xin chào');
    expect(speaks, 2);
    expect(languages, 2, reason: 'engine mới chưa được đặt tiếng Việt');
  });
}
