import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Cả màn hình là nút: chạm để nói hoặc gửi, giữ 5 giây để kết thúc phiên.
class TouchArea extends StatelessWidget {
  /// Để trống hành động khi phiên chưa mở.
  const TouchArea({super.key, required this.child, this.onTap, this.onHold});

  static const holdDuration = Duration(seconds: 5);

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onHold;

  /// Nút bên trong vẫn được ưu tiên; TalkBack dùng các nút đó, không dùng vùng này.
  @override
  Widget build(BuildContext context) => RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        gestures: {
          TapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                  TapGestureRecognizer.new, (tap) => tap.onTap = onTap),
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                  () => LongPressGestureRecognizer(duration: holdDuration),
                  (hold) => hold.onLongPress = onHold),
        },
        child: child,
      );
}
