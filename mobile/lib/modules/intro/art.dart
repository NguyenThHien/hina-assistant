import 'package:flutter/material.dart';
import 'package:hina_mobile/app/theme.dart';

/// Mặt cười Hina trên khối hồng nghiêng (màn giới thiệu).
class HinaFace extends StatelessWidget {
  /// Chọn biểu tượng thay mặt cười mặc định nếu có.
  const HinaFace({super.key, this.icon});

  final IconData? icon; // null = mặt cười

  /// Dựng mặt cười hoặc biểu tượng giới thiệu trang trí.
  @override
  Widget build(BuildContext context) {
    final c = HinaColors.of(context);
    final icon = this.icon;
    return ExcludeSemantics(
      child: SizedBox(
        height: 265,
        child: Center(
          child: Transform.rotate(
            angle: -0.17,
            child: Container(
              width: 188,
              height: 188,
              decoration: const BoxDecoration(
                borderRadius: BorderRadius.all(Radius.elliptical(100, 92)),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFFFFF4F9), Color(0xFFF3D2E2)],
                ),
              ),
              alignment: Alignment.center,
              child: Transform.rotate(
                angle: 0.17,
                child: Container(
                  width: 119,
                  height: 119,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFAFD),
                    borderRadius: BorderRadius.circular(55),
                  ),
                  alignment: Alignment.center,
                  child: icon == null
                      ? CustomPaint(
                          size: const Size(58, 44), painter: _Smile(c.accent))
                      : Icon(icon, size: 34, color: c.ink),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Smile extends CustomPainter {
  /// Chọn màu vẽ mắt và nụ cười.
  const _Smile(this.color);
  final Color color;

  /// Vẽ mắt và nụ cười Hina bằng màu chủ đạo.
  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = color;
    canvas.drawRRect(
        RRect.fromLTRBR(11, 7, 17, 18, const Radius.circular(3)), fill);
    canvas.drawRRect(
        RRect.fromLTRBR(41, 7, 47, 18, const Radius.circular(3)), fill);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
        const Rect.fromLTWH(22, 18, 14, 14), 0.3, 2.5, false, stroke);
  }

  /// Chỉ vẽ lại mặt cười khi màu thay đổi.
  @override
  bool shouldRepaint(_Smile old) => old.color != color;
}
