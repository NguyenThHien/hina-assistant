import 'package:flutter/material.dart';
import 'package:hina_mobile/app/theme.dart';

enum ButtonKind { primary, secondary, ghost }

class HinaButton extends StatelessWidget {
  /// Gắn nhãn, biểu tượng, hành động và kiểu màu của nút.
  const HinaButton(this.label,
      {super.key,
      required this.onPressed,
      this.kind = ButtonKind.primary,
      this.icon});

  final String label;
  final VoidCallback? onPressed;
  final ButtonKind kind;
  final IconData? icon;

  /// Dựng nút có vùng chạm lớn và màu theo vai trò.
  @override
  Widget build(BuildContext context) {
    final c = HinaColors.of(context);
    final (bg, fg) = switch (kind) {
      ButtonKind.primary => (c.accent, Colors.white),
      ButtonKind.secondary => (c.accentSoft, c.ink),
      ButtonKind.ghost => (Colors.transparent, c.ink),
    };
    return FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: bg,
        foregroundColor: fg,
        disabledBackgroundColor: bg.withValues(alpha: 0.5),
        disabledForegroundColor: fg.withValues(alpha: 0.7),
        minimumSize: const Size.fromHeight(54),
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(
            fontFamily: 'Quicksand', fontSize: 16, fontWeight: FontWeight.w600),
        elevation: 0,
      ),
      child: icon == null
          ? Text(label, textAlign: TextAlign.center)
          : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 22),
              const SizedBox(width: 8),
              Flexible(child: Text(label, textAlign: TextAlign.center)),
            ]),
    );
  }
}
