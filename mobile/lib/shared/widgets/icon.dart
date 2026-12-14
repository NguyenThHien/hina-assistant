import 'package:flutter/material.dart';
import 'package:hina_mobile/app/theme.dart';

/// Ô vuông bo góc chứa icon (hàng quyền, thẻ cài đặt, hộp thoại).
class SymbolBox extends StatelessWidget {
  /// Chọn biểu tượng, kích thước và màu nền của ô.
  const SymbolBox(this.icon, {super.key, this.size = 46, this.background});

  final IconData icon;
  final double size;
  final Color? background;

  /// Dựng ô biểu tượng theo kích thước và màu đã chọn.
  @override
  Widget build(BuildContext context) {
    final c = HinaColors.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: background ?? c.accentSoft,
        borderRadius: BorderRadius.circular(size / 3),
      ),
      child: Icon(icon, size: size / 2, color: c.ink),
    );
  }
}
