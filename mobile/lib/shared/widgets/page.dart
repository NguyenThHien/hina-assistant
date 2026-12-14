import 'package:flutter/material.dart';
import 'package:hina_mobile/app/routes.dart';
import 'package:hina_mobile/app/theme.dart';

/// Khung chung: AppBar có chữ "hina ✿", nút Trang chủ, Camera và Cài đặt; nội dung cuộn được.
class HinaPage extends StatelessWidget {
  /// Ghép nội dung và các hành động cuối trang vào khung chung.
  const HinaPage(
      {super.key,
      required this.route,
      required this.children,
      this.fill,
      this.actions,
      this.pinActions = false});

  final String route;
  final List<Widget> children;

  /// Phần chiếm hết chỗ còn lại, ví dụ camera; chữ phía trên cuộn khi quá dài.
  final Widget? fill;
  final List<Widget>? actions; // nằm cuối trang

  /// Giữ hành động luôn trong tầm tay, chỉ phần nội dung phía trên được cuộn.
  final bool pinActions;

  /// Chữ ở trên (tối đa 40% chiều cao), phần lấp đầy ở giữa, nút ở dưới.
  Widget _filled(Widget footer) => LayoutBuilder(
        builder: (context, box) => Column(children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * .4),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(23, 14, 23, 10),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children),
            ),
          ),
          Expanded(
            child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: fill),
          ),
          footer,
        ]),
      );

  /// Dựng khung trang cuộn, điều hướng và nút cuối trang.
  @override
  Widget build(BuildContext context) {
    final c = HinaColors.of(context);
    final footer = Padding(
      padding: const EdgeInsets.fromLTRB(23, 12, 23, 20),
      child: Column(
        mainAxisSize: pinActions ? MainAxisSize.min : MainAxisSize.max,
        mainAxisAlignment: MainAxisAlignment.end,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, a) in (actions ?? const <Widget>[]).indexed) ...[
            if (i > 0) const SizedBox(height: 9),
            a,
          ],
        ],
      ),
    );
    return Scaffold(
      appBar: AppBar(
        backgroundColor: c.paper,
        surfaceTintColor: c.paper,
        automaticallyImplyLeading: false,
        toolbarHeight: 65,
        shape: Border(bottom: BorderSide(color: c.line)),
        title: Semantics(
          label: 'Hina',
          excludeSemantics: true,
          child: Row(children: [
            Text('hina',
                style: TextStyle(fontSize: 30, color: c.accent, height: 1)),
            const SizedBox(width: 6),
            Icon(Icons.local_florist, size: 20, color: c.accent),
          ]),
        ),
        actions: [
          _NavIcon(Icons.home_outlined, 'Trang chủ', Routes.home, route),
          _NavIcon(Icons.photo_camera_outlined, 'Camera', Routes.camera, route),
          _NavIcon(Icons.settings_outlined, 'Cài đặt', Routes.settings, route),
          const SizedBox(width: 13),
        ],
      ),
      body: SafeArea(
        child: fill != null
            ? _filled(footer)
            : Column(children: [
                Expanded(
                  child: CustomScrollView(slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(23, 25, 23, 0),
                      sliver: SliverList.list(children: children),
                    ),
                    if (!pinActions)
                      SliverFillRemaining(hasScrollBody: false, child: footer),
                  ]),
                ),
                if (pinActions) footer,
              ]),
      ),
    );
  }
}

class _NavIcon extends StatelessWidget {
  /// Gắn biểu tượng điều hướng với nhãn đọc và tuyến đích.
  const _NavIcon(this.icon, this.label, this.target, this.current);

  final IconData icon;
  final String label;
  final String target;
  final String current;

  /// Dựng nút điều hướng có nhãn và trạng thái trang hiện tại.
  @override
  Widget build(BuildContext context) {
    final c = HinaColors.of(context);
    final here = target == current;
    return IconButton(
      tooltip: label,
      isSelected: here,
      style: IconButton.styleFrom(
        backgroundColor: here ? c.accentSoft : null,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        minimumSize: const Size(48, 48), // vùng chạm tối thiểu cho TalkBack
      ),
      icon: Icon(icon, color: c.ink, size: 22),
      onPressed: here ? null : () => goTo(context, target),
    );
  }
}
