import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/app/policy.dart';

void main() {
  test('cho phép tắt retry và đổi toàn bộ lịch nối lại', () {
    final policy = RuntimePolicy()
      ..update({
        'session_retry_attempts': 0,
        'connection_retry_delays_s': [0.1, 0.2],
      });
    expect(policy.count('session_retry_attempts', 2), 0);
    expect(policy.durations('connection_retry_delays_s', []),
        [const Duration(milliseconds: 100), const Duration(milliseconds: 200)]);
    policy.update({'connection_retry_delays_s': []});
    expect(policy.durations('connection_retry_delays_s', [Duration.zero]),
        isEmpty);
  });

  test('bỏ cấu hình âm, không nguyên hoặc không hữu hạn', () {
    final policy = RuntimePolicy();
    for (final invalid in [-1, 1.5, double.nan, '2']) {
      policy.update({'attempts': invalid});
      expect(policy.count('attempts', 2), 2);
    }
    policy.update({
      'delays': [1, -2]
    });
    expect(policy.durations('delays', [const Duration(seconds: 3)]),
        [const Duration(seconds: 3)]);
  });
}
