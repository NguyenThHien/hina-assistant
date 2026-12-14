import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/request/deadline.dart';
import 'package:hina_mobile/modules/request/pending.dart';

void main() {
  test('audio ACK of one request does not cancel receipt timeout of another',
      () async {
    final failed = Completer<int>();
    final pending = PendingRequests(
        requestTimeout: const Duration(seconds: 10),
        receiptTimeout: const Duration(milliseconds: 20),
        onTimeout: (_) {},
        onReceiptTimeout: (id) {
          if (!failed.isCompleted) failed.complete(id);
        });
    addTearDown(pending.clear);
    pending.start(1);
    pending.start(2);
    pending.sent(10, 1);
    pending.sent(20, 2);
    pending.acknowledge(10);
    expect(await failed.future.timeout(const Duration(seconds: 2)), 2);
    expect(pending.contains(1), isTrue);
  });

  test('clarification deadline excludes time paused for hazard playback',
      () async {
    var fired = false;
    final deadline =
        ResponseDeadline(const Duration(milliseconds: 30), () => fired = true);
    addTearDown(deadline.cancel);
    deadline.pause();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(fired, isFalse);
    deadline.resume();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(fired, isTrue);
  });

  test('canonical hazard event preserves expiry and supplied Vietnamese speech',
      () {
    final event = ServerEvent.fromJson({
      'type': 'alert',
      'alert_id': 'a1',
      'track_id': 't1',
      'risk_level': 'HIGH',
      'hazard_type': 'car',
      'position': 'ahead',
      'alert_text': 'Cảnh báo, có vật cản phía trước.',
      'expires_at': 123.0
    }) as AlertEvent;
    expect(event.level, 'danger');
    expect(event.eventId, 'a1');
    expect(event.trackId, 't1');
    expect(event.expiresAt, 123);
    expect(event.speech, 'Cảnh báo, có vật cản phía trước.');
  });

  test('expired scene result preserves independent OCR text', () {
    const result = ResultEvent(
        requestId: 1,
        intent: 'MULTI_INTENT',
        text: 'old scene and text',
        expiresAt: 100,
        parts: [
          {'text': 'Cửa ở bên trái.', 'expires_at': 100.0},
          {'text': 'Nội dung văn bản đã đọc.', 'expires_at': null},
        ]);
    final current = result.currentText(101);
    expect(current, contains('Nội dung văn bản đã đọc.'));
    expect(current, isNot(contains('Cửa ở bên trái.')));
    expect(current, contains('không còn cập nhật'));
    expect(result.withAudio(null).currentText(101), current);
  });
}
