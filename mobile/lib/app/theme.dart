import 'package:flutter/material.dart';

// Chữ đậm trên nền sáng (~12:1) để người nhìn kém vẫn đọc được.
const _paper = Color(0xFFFFFBFD);
const _line = Color(0xFFF1E4EB);
const _ink = Color(0xFF402A38);
const _accent = Color(0xFF733B55);
const _accentSoft = Color(0xFFFAEDF3);

@immutable
class HinaColors extends ThemeExtension<HinaColors> {
  const HinaColors({
    required this.paper,
    required this.line,
    required this.ink,
    required this.accent,
    required this.accentSoft,
  });

  static const standard = HinaColors(
      paper: _paper,
      line: _line,
      ink: _ink,
      accent: _accent,
      accentSoft: _accentSoft);

  final Color paper;
  final Color line;
  final Color ink;
  final Color accent; // nền nút chính, chữ trắng
  final Color accentSoft;

  static HinaColors of(BuildContext context) =>
      Theme.of(context).extension<HinaColors>() ?? standard;

  @override
  HinaColors copyWith() => this;

  @override
  HinaColors lerp(HinaColors? other, double t) => other ?? this;
}

ThemeData hinaTheme() {
  const c = HinaColors.standard;
  return ThemeData(
    useMaterial3: true,
    fontFamily: 'Quicksand',
    scaffoldBackgroundColor: c.paper,
    colorScheme: ColorScheme.fromSeed(seedColor: c.accent, surface: c.paper),
    textTheme: ThemeData.light().textTheme.apply(
          fontFamily: 'Quicksand',
          bodyColor: c.ink,
          displayColor: c.ink,
        ),
    iconTheme: IconThemeData(color: c.ink),
    extensions: const [c],
  );
}
