import 'package:flutter/material.dart';
import 'package:hina_mobile/app/theme.dart';

/// Thẻ trắng viền hồng nhạt; bấm được nếu có onTap.
class HinaCard extends StatelessWidget {
  /// Bọc nội dung trong thẻ, thêm hành động bấm khi cần.
  const HinaCard(
      {super.key,
      required this.child,
      this.onTap,
      this.padding = const EdgeInsets.all(14)});

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsets padding;

  /// Dựng thẻ nội dung có thể bấm khi gán hành động.
  @override
  Widget build(BuildContext context) {
    final c = HinaColors.of(context);
    final shape = RoundedRectangleBorder(
      side: BorderSide(color: c.line),
      borderRadius: BorderRadius.circular(18),
    );
    return Material(
      color: Colors.white,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child:
          InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
    );
  }
}
