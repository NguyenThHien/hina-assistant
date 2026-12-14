import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hina_mobile/app/theme.dart';

/// Nút tròn lớn cho hành động chính của màn phiên; tỏa vòng khi Hina đang nghe.
class TalkButton extends StatefulWidget {
  /// Nhận biểu tượng, nhãn và hành động ứng với trạng thái phiên.
  const TalkButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.listening = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool listening;

  /// Tạo trạng thái giữ hoạt ảnh vòng tỏa.
  @override
  State<TalkButton> createState() => _TalkButtonState();
}

class _TalkButtonState extends State<TalkButton>
    with SingleTickerProviderStateMixin {
  static const _diameter = 104.0;
  static const _ringSpread = 26.0;

  late final _pulse = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1400));

  /// Áp dụng lại tùy chọn giảm chuyển động của hệ thống.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  /// Bật hoặc tắt vòng tỏa khi trạng thái nghe thay đổi.
  @override
  void didUpdateWidget(TalkButton old) {
    super.didUpdateWidget(old);
    _sync();
  }

  /// Chỉ chạy hoạt ảnh khi đang nghe và người dùng không tắt chuyển động.
  void _sync() {
    final animate =
        widget.listening && !MediaQuery.disableAnimationsOf(context);
    if (animate && !_pulse.isAnimating) {
      unawaited(_pulse.repeat());
    } else if (!animate && _pulse.isAnimating) {
      _pulse
        ..stop()
        ..value = 0;
    }
  }

  /// Giải phóng bộ điều khiển hoạt ảnh.
  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  /// Dựng nút có một nhãn đọc duy nhất cho TalkBack.
  @override
  Widget build(BuildContext context) {
    final c = HinaColors.of(context);
    final enabled = widget.onPressed != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      onTap: widget.onPressed,
      excludeSemantics: true,
      // Cả chữ lẫn hình tròn đều bấm được.
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox.square(
            dimension: _diameter + _ringSpread,
            child: Stack(alignment: Alignment.center, children: [
              AnimatedBuilder(
                animation: _pulse,
                builder: (context, _) => Container(
                  width: _diameter + _ringSpread * _pulse.value,
                  height: _diameter + _ringSpread * _pulse.value,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: c.accent.withValues(
                        alpha: widget.listening ? 0.3 * (1 - _pulse.value) : 0),
                  ),
                ),
              ),
              Material(
                color: enabled ? c.accent : c.accent.withValues(alpha: 0.45),
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: widget.onPressed,
                  child: SizedBox.square(
                    dimension: _diameter,
                    child: Icon(widget.icon, size: 46, color: Colors.white),
                  ),
                ),
              ),
            ]),
          ),
          Text(widget.label,
              textAlign: TextAlign.center,
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }
}
