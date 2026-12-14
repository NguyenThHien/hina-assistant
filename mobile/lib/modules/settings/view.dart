import 'package:flutter/material.dart';
import 'package:hina_mobile/app/prefs.dart';
import 'package:hina_mobile/app/routes.dart';
import 'package:hina_mobile/app/theme.dart';
import 'package:hina_mobile/shared/widgets/card.dart';
import 'package:hina_mobile/shared/widgets/heading.dart';
import 'package:hina_mobile/shared/widgets/icon.dart';
import 'package:hina_mobile/shared/widgets/page.dart';

/// Cài đặt chỉ có công tắc cảnh báo nguy hiểm.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.prefs});

  final AppPrefs prefs;

  @override
  Widget build(BuildContext context) {
    final c = HinaColors.of(context);
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) => HinaPage(
        route: Routes.settings,
        children: [
          const HinaHeading('Cài đặt'),
          const SizedBox(height: 23),
          MergeSemantics(
            child: HinaCard(
              onTap: () => prefs.safetyEnabled = !prefs.safetyEnabled,
              child: Row(children: [
                const SymbolBox(Icons.warning_amber),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Cảnh báo nguy hiểm',
                            style: TextStyle(fontSize: 16)),
                        SizedBox(height: 3),
                        Text(
                            'Hina dùng camera để báo nguy hiểm phía trước trong phiên hỗ trợ.',
                            style: TextStyle(fontSize: 14, height: 1.5)),
                      ]),
                ),
                const SizedBox(width: 10),
                Switch(
                  value: prefs.safetyEnabled,
                  onChanged: (v) => prefs.safetyEnabled = v,
                  activeTrackColor: c.accent,
                  inactiveTrackColor: const Color(0xFFE4D4DC),
                  thumbColor: const WidgetStatePropertyAll(Colors.white),
                  trackOutlineColor:
                      const WidgetStatePropertyAll(Colors.transparent),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}
