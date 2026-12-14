import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/home/view.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/controller.dart';

import '../support/fakes.dart';

void main() {
  testWidgets('Bắt đầu mở phiên mới mà không tự ghi âm', (tester) async {
    final network = FakeNetwork();
    final controller = SessionController(
      network: network,
      camera: FakeCamera(),
      capture: FakeCapture(),
      playback: FakePlayback(),
      permissions:
          FakePermissions(PermissionResult.granted, PermissionResult.granted),
      frameInterval: const Duration(hours: 1),
      dangerRepeatGap: const Duration(milliseconds: 1),
    );
    var disposed = false;
    addTearDown(() {
      if (!disposed) controller.dispose();
    });

    await controller.start();
    await controller.startNewSession();
    network.emit(const ConnectedEvent());
    await tester.pump(const Duration(milliseconds: 20));

    await controller.toggleListening();
    await controller.toggleListening();
    network.emit(const ResultEvent(
        requestId: 1, intent: 'END_SESSION', text: 'Tạm biệt'));
    await tester.pump(const Duration(milliseconds: 20));
    expect(controller.state, SessionState.ended);

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: HomeScreen(controller: controller),
    ));

    await tester.tap(find.text('Bắt đầu'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(network.connects, 2);
    expect(controller.state, isNot(SessionState.listening));
    expect(
        network.sent.where((item) => item.startsWith('audio:')), hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    disposed = true;
    await tester.pumpAndSettle();
  });
}
