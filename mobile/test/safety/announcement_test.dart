import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/network/manager.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/modules/session/messages.dart';

import '../support/fakes.dart';

/// Đúng thứ tự của máy chủ thật: trước phiên chưa biết gì về cảnh báo,
/// lúc kích hoạt thì xác nhận xong rồi mới phát trạng thái.
class _RealOrderNetwork extends FakeNetwork {
  bool safetyWorks = true;

  @override
  Future<Map<String, dynamic>> checkReadiness(
          {bool safetyEnabled = true}) async =>
      {'ready': true, 'accepting_sessions': true};

  @override
  Future<void> activate(Uint8List image, Uint8List audio,
      {DateTime? capturedAt,
      Future<SessionValidationInputs> Function()? refreshInputs}) {
    final activated = Completer<void>();
    Timer.run(() {
      activated.complete();
      emit(SessionStatusEvent(
          state: 'ACTIVE',
          safetyAvailable: safetyWorks,
          safetyEnabled: true,
          connectionId: 'c1'));
    });
    return activated.future;
  }
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 30));

void main() {
  Future<(SessionController, FakePlayback)> open(
      _RealOrderNetwork network) async {
    final playback = FakePlayback();
    final controller = SessionController(
        network: network,
        camera: FakeCamera(),
        capture: FakeCapture(),
        playback: playback,
        permissions: FakePermissions(
            PermissionResult.granted, PermissionResult.granted));
    addTearDown(controller.dispose);
    await controller.start();
    await settle();
    return (controller, playback);
  }

  test('mở App không báo cảnh báo hỏng khi máy chủ chưa kiểm tra', () async {
    final (controller, playback) = await open(_RealOrderNetwork());

    expect(controller.message, sessionReadyMessage);
    expect(playback.spoken, isNot(contains(sessionReadyWithoutSafetyMessage)));
  });

  for (final (works, expected) in [
    (true, sessionStartedMessage),
    (false, sessionStartedWithoutSafetyMessage),
  ]) {
    test('mở phiên đọc đúng trạng thái cảnh báo: ${works ? 'bật' : 'hỏng'}',
        () async {
      final network = _RealOrderNetwork()..safetyWorks = works;
      final (controller, _) = await open(network);

      await controller.startNewSession();
      network.emit(const ConnectedEvent());
      await settle();

      expect(controller.message, expected);
    });
  }
}
