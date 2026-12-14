import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/voice/clips.dart';

void main() {
  test('mọi câu thông báo cố định đều có giọng máy chủ ghi sẵn', () {
    final source = File('lib/modules/session/messages.dart')
        .readAsStringSync()
        .replaceAll(RegExp(r"'\s*\n\s*'"), '');
    final phrases = RegExp(r"const \w+ =\s*'([^']+)';")
        .allMatches(source)
        .map((m) => m.group(1))
        .toList();
    expect(phrases, isNotEmpty);
    for (final phrase in phrases) {
      expect(voiceClips, contains(phrase));
    }
    expect(voiceClips, contains('Chú ý, có người ở bên trái.'));
    for (final asset in voiceClips.values) {
      expect(File('assets/$asset').existsSync(), isTrue, reason: asset);
    }
  });
}
