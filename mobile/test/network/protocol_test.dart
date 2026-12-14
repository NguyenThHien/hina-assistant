import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/network/protocol.dart';

void main() {
  group('frame', () {
    test(
        'encodes header as kind + uint32 big-endian request id (matches server)',
        () {
      final bytes = encodeFrame(Kind.image, 5, Uint8List.fromList([97, 98]));
      expect(bytes, [2, 0, 0, 0, 5, 97, 98]);
    });

    test('decode is the inverse of encode', () {
      final frame = decodeFrame(
          encodeFrame(Kind.audio, 70000, Uint8List.fromList([1, 2, 3])));
      expect(frame.kind, Kind.audio);
      expect(frame.requestId, 70000);
      expect(frame.payload, [1, 2, 3]);
    });

    test('rejects short frames and unknown kinds', () {
      expect(
          () => decodeFrame(Uint8List(0)), throwsA(isA<ProtocolException>()));
      expect(() => decodeFrame(Uint8List.fromList([2, 0])),
          throwsA(isA<ProtocolException>()));
      expect(
        () => decodeFrame(Uint8List.fromList([99, 0, 0, 0, 1])),
        throwsA(isA<ProtocolException>()),
      );
    });
  });

  group('ServerEvent.fromJson', () {
    test('parses audio receipt and preserves error code and request id', () {
      final receipt =
          ServerEvent.fromJson({'type': 'AUDIO_RECEIVED', 'request_id': 9});
      expect((receipt as AudioReceivedEvent).requestId, 9);
      final error = ServerEvent.fromJson({
        'type': 'error',
        'code': 'ASR_TIMEOUT',
        'request_id': 9,
        'message': 'upstream'
      }) as ErrorEvent;
      expect(error.code, 'ASR_TIMEOUT');
      expect(error.requestId, 9);
      expect(
          ServerEvent.fromJson({'type': 'AUDIO_RECEIVED', 'request_id': '9'}),
          isNull);
    });
    test('parses result, alert, error', () {
      final result = ServerEvent.fromJson({
        'type': 'result',
        'request_id': 7,
        'intent': 'READ_TEXT',
        'text': 'Nhà thuốc',
      });
      expect(result, isA<ResultEvent>());

      final alert = ServerEvent.fromJson({
        'type': 'alert',
        'alert_id': '1',
        'track_id': 't1',
        'risk_level': 'HIGH',
        'hazard_type': 'person',
        'position': 'ahead',
        'alert_text': 'Nguy hiểm! Người phía trước.',
        'expires_at': 4102444800,
      });
      expect((alert as AlertEvent).speech, 'Nguy hiểm! Người phía trước.');

      expect(ServerEvent.fromJson({'type': 'error', 'message': 'x'}),
          isA<ErrorEvent>());
    });

    test(
        'returns null for unknown type or wrong field types instead of throwing',
        () {
      expect(ServerEvent.fromJson({'type': 'nope'}), isNull);
      expect(
        ServerEvent.fromJson(
            {'type': 'result', 'request_id': 'x', 'intent': 1, 'text': null}),
        isNull,
      );
    });
  });
}
