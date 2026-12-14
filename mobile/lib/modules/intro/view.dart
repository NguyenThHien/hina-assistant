import 'package:flutter/material.dart';
import 'package:hina_mobile/app/prefs.dart';
import 'package:hina_mobile/app/routes.dart';
import 'package:hina_mobile/app/theme.dart';
import 'package:hina_mobile/modules/intro/art.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/shared/widgets/button.dart';
import 'package:hina_mobile/shared/widgets/heading.dart';
import 'package:hina_mobile/shared/widgets/page.dart';

const _pages = [
  (
    null,
    'Mình là Hina,\nrất vui được gặp bạn.',
    'Một người bạn nhỏ luôn sẵn sàng đồng hành cùng bạn.'
  ),
  (
    Icons.mic_none,
    'Bấm nút rồi nói,\nmình sẽ lắng nghe.',
    'Đọc chữ, tìm đồ vật và mô tả những gì đang ở trước mặt.'
  ),
  (
    Icons.favorite_border,
    'Mỗi ngày một chút\ndễ dàng hơn.',
    'Cùng chuẩn bị vài thiết lập nhỏ để bắt đầu nhé.'
  ),
];

/// Ba trang giới thiệu, chuyển bằng nút (không vuốt) để TalkBack dùng dễ.
class OnboardingScreen extends StatefulWidget {
  /// Nhận tùy chọn và phiên để hoàn tất thiết lập ban đầu.
  const OnboardingScreen(
      {super.key, required this.prefs, required this.controller});

  final AppPrefs prefs;
  final SessionController controller;

  /// Tạo trạng thái theo dõi trang giới thiệu hiện tại.
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  int _index = 0;

  /// Lưu hoàn tất giới thiệu và chọn màn tiếp theo theo quyền hiện có.
  Future<void> _finish() async {
    widget.prefs.onboarded = true;
    final c = widget.controller;
    final granted = await c.permissions.check() == PermissionResult.granted;
    if (!mounted) return;
    if (granted) {
      await c.start();
      if (mounted) goTo(context, Routes.home);
    } else {
      await Navigator.of(context).pushReplacementNamed(Routes.permissions);
    }
  }

  /// Dựng trang giới thiệu hiện tại và nút chuyển trang.
  @override
  Widget build(BuildContext context) {
    final (icon, title, hint) = _pages[_index];
    final last = _index == _pages.length - 1;
    return HinaPage(
      route: '/onboarding',
      actions: [
        _Dots(index: _index, count: _pages.length),
        HinaButton(
          last ? 'Thiết lập Hina' : 'Tiếp tục',
          onPressed: last ? _finish : () => setState(() => _index++),
        ),
        HinaButton('Bỏ qua giới thiệu',
            kind: ButtonKind.ghost, onPressed: _finish),
      ],
      children: [
        HinaFace(icon: icon),
        HinaHeading(title, hint: hint),
      ],
    );
  }
}

class _Dots extends StatelessWidget {
  /// Nhận trang hiện tại và tổng số trang giới thiệu.
  const _Dots({required this.index, required this.count});

  final int index;
  final int count;

  /// Dựng chỉ báo tiến trình có nhãn số trang.
  @override
  Widget build(BuildContext context) {
    final c = HinaColors.of(context);
    return Semantics(
      label: 'Trang ${index + 1} trên $count',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 13),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < count; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                margin: const EdgeInsets.symmetric(horizontal: 3.5),
                width: i == index ? 24 : 6,
                height: 6,
                decoration: BoxDecoration(
                  color: i == index ? c.accent : const Color(0xFFEDD8E2),
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
