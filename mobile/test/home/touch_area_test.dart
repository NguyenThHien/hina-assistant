import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hina_mobile/modules/home/touch_area.dart';

void main() {
  testWidgets('chạm là nói, giữ đủ 5 giây mới kết thúc', (tester) async {
    var taps = 0;
    var holds = 0;
    await tester.pumpWidget(MaterialApp(
        home: TouchArea(
            onTap: () => taps++,
            onHold: () => holds++,
            child: const SizedBox.expand())));
    const spot = Offset(100, 100);

    await tester.tapAt(spot);
    await tester.pump();
    expect((taps, holds), (1, 0));

    final shortPress = await tester.startGesture(spot);
    await tester.pump(const Duration(seconds: 2));
    await shortPress.up();
    await tester.pump();
    expect(holds, 0);

    final longPress = await tester.startGesture(spot);
    await tester.pump(const Duration(seconds: 6));
    await longPress.up();
    await tester.pump();
    expect((taps, holds), (2, 1));
  });
}
