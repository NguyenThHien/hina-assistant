import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/voice/detector.dart';

void main() {
  const frame = Duration(milliseconds: 100);

  test('Không kết thúc lượt thu khi người dùng chưa bắt đầu nói', () {
    final activity = SpeechActivity();
    for (var i = 0; i < 30; i++) {
      activity.add(-75, frame);
    }
    expect(activity.hasSpeech, isFalse);
    expect(activity.ended, isFalse);
  });

  test('Giọng nhỏ đủ dài được phát hiện, tiếng động ngắn bị bỏ qua', () {
    final activity = SpeechActivity();
    activity.add(-35, frame);
    expect(activity.hasSpeech, isFalse);
    activity.add(-75, frame);
    activity.add(-35, frame);
    activity.add(-35, frame);
    expect(activity.hasSpeech, isTrue);
  });

  test('Âm cuối nhỏ hơn ngưỡng kích hoạt không bị coi là im lặng', () {
    final activity = SpeechActivity()..reset(hasSpeech: true);
    for (var i = 0; i < 15; i++) {
      activity.add(-44, frame);
    }
    expect(activity.ended, isFalse);
    for (var i = 0; i < 9; i++) {
      activity.add(-75, frame);
    }
    expect(activity.ended, isFalse);
    activity.add(-75, frame);
    expect(activity.ended, isTrue);
  });

  test('Tiếng nói trở lại đặt lại bộ đếm im lặng', () {
    final activity = SpeechActivity()..reset(hasSpeech: true);
    for (var i = 0; i < 9; i++) {
      activity.add(-75, frame);
    }
    activity.add(-35, frame);
    activity.add(-75, frame);
    expect(activity.ended, isFalse);
    expect(activity.quiet, frame);
    activity.reset();
    expect(activity.hasSpeech, isFalse);
    expect(activity.quiet, Duration.zero);
  });
}
