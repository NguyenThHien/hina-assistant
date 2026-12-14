import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/camera/preview.dart';
import 'package:hina_mobile/modules/home/view.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/shared/device/probe.dart';

import '../support/fakes.dart';

class _RetryCamera extends FakeCamera implements DeviceProbe {
  bool unavailable = true;
  @override
  Future<void> check() async {
    if (unavailable) throw StateError('Camera chưa mở được.');
  }
}

SessionController controller(FakeNetwork network, {FakeCamera? camera}) =>
    SessionController(
      network: network,
      camera: camera ?? FakeCamera(),
      capture: FakeCapture(),
      playback: FakePlayback(),
      permissions:
          FakePermissions(PermissionResult.granted, PermissionResult.granted),
      frameInterval: const Duration(hours: 1),
    );

void main() {
  testWidgets('camera mở rộng theo màn hình điện thoại', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
      child: CameraPreviewPanel(camera: FakeCamera()),
    ))));
    expect(tester.getSize(find.byType(CameraPreviewPanel)).height,
        greaterThanOrEqualTo(320));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'lỗi camera có hướng dẫn và nút thử lại, vẫn đọc được ở cỡ chữ lớn',
      (tester) async {
    final camera = _RetryCamera();
    final app = controller(FakeNetwork(), camera: camera);
    var disposed = false;
    addTearDown(() {
      if (!disposed) app.dispose();
    });
    await app.start();
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: HomeScreen(controller: app),
    ));
    expect(app.state, SessionState.error);
    expect(find.textContaining('đóng ứng dụng khác'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('Kiểm tra lại'), 200);
    await tester.ensureVisible(find.text('Kiểm tra lại'));
    await tester.pump();
    camera.unavailable = false;
    await tester.tap(find.text('Kiểm tra lại'));
    await tester.pump(const Duration(milliseconds: 30));
    expect(app.state, SessionState.ready);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
    disposed = true;
    await tester.pumpAndSettle();
  });

  testWidgets(
      'kích hoạt thất bại giữ lý do trên màn ghi âm để người dùng thử lại',
      (tester) async {
    final network = FakeNetwork();
    final app = controller(network);
    var disposed = false;
    addTearDown(() {
      if (!disposed) app.dispose();
    });
    await app.start();
    await tester.pumpWidget(MaterialApp(home: HomeScreen(controller: app)));
    await tester.tap(find.text('Bắt đầu'));
    await tester.pump(const Duration(milliseconds: 30));
    const reason =
        'Không thể kích hoạt phiên hỗ trợ. Vui lòng kiểm tra camera và micro.';
    network.emit(const ConnectionFailedEvent(reason));
    await tester.pump(const Duration(milliseconds: 30));
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.text(reason), findsOneWidget);
    expect(app.state, SessionState.error);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
    disposed = true;
    await tester.pumpAndSettle();
  });

  testWidgets('đang ghi âm thì TalkBack không đọc chen vào micro',
      (tester) async {
    final network = FakeNetwork();
    final app = controller(network);
    var disposed = false;
    addTearDown(() {
      if (!disposed) app.dispose();
    });
    await app.start();
    await app.startNewSession();
    network.emit(const ConnectedEvent());
    await tester.pumpWidget(MaterialApp(home: HomeScreen(controller: app)));
    await tester.pump(const Duration(milliseconds: 30));
    final live = find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.liveRegion == true);
    expect(live, findsOneWidget);
    await app.toggleListening();
    await tester.pump(const Duration(milliseconds: 30));
    expect(app.state, SessionState.listening);
    expect(live, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
    disposed = true;
    await tester.pumpAndSettle();
  });

  testWidgets('màn phiên dành phần lớn màn hình cho camera', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final app = SessionController(
        network: FakeNetwork(),
        camera: FakeCamera(),
        capture: FakeCapture(),
        playback: FakePlayback(),
        permissions: FakePermissions(
            PermissionResult.granted, PermissionResult.granted));
    addTearDown(app.dispose);
    await tester.pumpWidget(MaterialApp(home: HomeScreen(controller: app)));
    expect(tester.getSize(find.byType(CameraPreviewPanel)).height,
        greaterThan(320));
    expect(tester.takeException(), isNull);
    // Rời màn để việc hủy lượt thu (hẹn sau khung hình) chạy xong trong test.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
