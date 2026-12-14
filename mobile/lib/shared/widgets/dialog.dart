import 'package:flutter/material.dart';
import 'package:hina_mobile/app/theme.dart';
import 'package:hina_mobile/shared/widgets/button.dart';
import 'package:hina_mobile/shared/widgets/icon.dart';

/// Hộp thoại kiểu Hina: icon, tiêu đề, mô tả, (hộp hướng dẫn), nút chính + "Để sau".
Future<bool> showHinaDialog(
  BuildContext context, {
  required IconData icon,
  required String title,
  required String text,
  required String confirm,
  String? guide,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierColor: const Color(0x734E3745),
    builder: (context) {
      final c = HinaColors.of(context);
      return Dialog(
        backgroundColor: c.paper,
        insetPadding: const EdgeInsets.all(19),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(27)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 23, 20, 19),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: SymbolBox(icon, size: 57)),
              const SizedBox(height: 17),
              Semantics(
                header: true,
                child: Text(title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 21, height: 1.4)),
              ),
              const SizedBox(height: 12),
              Text(text,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 13, height: 1.75)),
              const SizedBox(height: 19),
              if (guide != null) ...[
                Container(
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                      color: c.accentSoft,
                      borderRadius: BorderRadius.circular(14)),
                  child: Text(guide,
                      style: const TextStyle(fontSize: 12, height: 1.9)),
                ),
                const SizedBox(height: 17),
              ],
              HinaButton(confirm,
                  onPressed: () => Navigator.pop(context, true)),
              const SizedBox(height: 8),
              HinaButton('Để sau',
                  kind: ButtonKind.ghost,
                  onPressed: () => Navigator.pop(context, false)),
            ],
          ),
        ),
      );
    },
  );
  return ok ?? false;
}
