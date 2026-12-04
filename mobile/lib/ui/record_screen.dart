import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:hina_mobile/session/session_controller.dart';
import 'package:hina_mobile/ui/camera_screen.dart';
import 'package:hina_mobile/ui/theme.dart';
import 'package:hina_mobile/ui/widgets.dart';

class RecordScreen extends StatefulWidget {
  /// Nhận phiên để điều khiển lượt nói và hiển thị kết quả.
  const RecordScreen({super.key, required this.controller});

  final SessionController controller;

  static bool get isOpen => _RecordScreenState.open > 0;

  /// Tạo trạng thái quản lý đồng hồ và lượt thu trên màn ghi âm.
  @override
  State<RecordScreen> createState() => _RecordScreenState();
}

class _RecordScreenState extends State<RecordScreen> {
  /// Số màn Ghi âm đang mở; app dựa vào đây để không mở chồng khi VAD kích hoạt.
  static int open = 0;

  final _clock = Stopwatch();
  Timer? _tick;
  bool _asked = false; // đã hỏi ít nhất một lần: nút đổi thành "Ghi âm lại"
  bool _leaving = false;
  bool _started = false; // vào màn là tự bắt đầu thu một lần

  SessionController get _c => widget.controller;

  /// Đăng ký bộ nghe và khởi tạo trạng thái khi mở màn.
  @override
  void initState() {
    super.initState();
    open++;
    _c.addListener(_onState);
    if (_c.state == SessionState.listening) {
      _startClock(); // VAD đã kích hoạt trước khi màn mở
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoStart());
  }

  /// Tự thu một lần khi vào màn nếu không chờ xác nhận kết thúc.
  void _autoStart() {
    if (_c.confirmationRequired) {
      _started = true;
      return;
    }
    if (_started ||
        !mounted ||
        (_c.state != SessionState.ready && _c.state != SessionState.ended)) {
      return;
    }
    _started = true;
    unawaited(_c.toggleListening());
  }

  /// Hủy bộ nghe và giải phóng tài nguyên khi đóng thành phần.
  @override
  void dispose() {
    open--;
    _c.removeListener(_onState);
    _tick?.cancel();
    // Rời màn giữa chừng: bỏ đoạn đang thu. Chạy sau frame vì nó báo listener khác.
    unawaited(Future(_c.cancelListening));
    super.dispose();
  }

  /// Đồng bộ đồng hồ và điều hướng với trạng thái phiên.
  void _onState() {
    if (_c.state == SessionState.listening && !_clock.isRunning) {
      _startClock();
    } else if (_c.state != SessionState.listening && _clock.isRunning) {
      _clock.stop();
      _tick?.cancel();
      _asked = true;
    }
    if (_c.state == SessionState.ended && !_c.isActive) _leave();
    if (!_started) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _autoStart());
    }
    setState(() {});
  }

  /// Đặt lại đồng hồ và cập nhật thời gian thu mỗi giây.
  void _startClock() {
    _started = true; // đang thu rồi thì không tự bắt đầu thêm lần nữa
    _clock
      ..reset()
      ..start();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  /// Phiên đã kết thúc: đóng màn Ghi âm sau frame để không đụng Navigator khi đang build.
  void _leave() {
    if (_leaving) return;
    _leaving = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    });
  }

  /// Chọn nhãn và hành động ghi âm theo trạng thái phiên.
  (String, VoidCallback?) _mainAction() => switch (_c.state) {
        SessionState.ready => (
            _asked ? 'Ghi âm lại' : 'Bắt đầu ghi âm',
            _c.toggleListening
          ),
        SessionState.listening => ('Dừng và gửi', _c.toggleListening),
        SessionState.waiting => ('Đang xử lý yêu cầu', null),
        SessionState.needsPermission || SessionState.permissionBlocked => (
            'Cấp quyền',
            () => goTo(context, Routes.permissions)
          ),
        SessionState.init => ('Đang kết nối', null),
        SessionState.disconnected => ('Đang kết nối lại', null),
        SessionState.error => ('Có lỗi, thử lại sau', null),
        SessionState.ended => ('Đã kết thúc phiên', null),
      };

  /// Dựng ghi âm, đồng hồ và xác nhận kết thúc phiên.
  @override
  Widget build(BuildContext context) {
    final listening = _c.state == SessionState.listening;
    final (label, action) = _mainAction();
    final s = _clock.elapsed.inSeconds;
    final time =
        '00:${s.toString().padLeft(2, '0')} / 00:${_c.maxListen.inSeconds.toString().padLeft(2, '0')}';
    return HinaPage(
      route: Routes.record,
      actions: [
        HinaButton(label, onPressed: action),
        if (_c.confirmationRequired) ...[
          HinaButton('Có, kết thúc phiên',
              onPressed: () => _c.confirmEndSession(true)),
          HinaButton('Không, tiếp tục',
              onPressed: () => _c.confirmEndSession(false)),
        ],
        if (_c.isActive && !_c.confirmationRequired)
          HinaButton('Kết thúc phiên', onPressed: _c.requestEndSession),
        HinaButton('Về trang chủ',
            kind: ButtonKind.ghost,
            onPressed: () => goTo(context, Routes.home)),
      ],
      children: [
        const SizedBox(height: 14),
        CameraBox(camera: _c.camera),
        const SizedBox(height: 14),
        Semantics(
          label: 'Thời gian ghi âm $s giây',
          excludeSemantics: true,
          child: Text(time,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 31)),
        ),
        _Wave(active: listening),
        const SizedBox(height: 3),
        // Câu trả lời đã được đọc bằng giọng nói; hiện chữ cho người còn thị lực một phần.
        Text(_c.message,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 16, height: 1.6)),
      ],
    );
  }
}

/// 21 vạch sóng âm; chỉ chuyển động khi đang ghi và hệ thống không tắt hiệu ứng.
class _Wave extends StatefulWidget {
  /// Bật chuyển động sóng âm theo trạng thái ghi âm.
  const _Wave({required this.active});

  final bool active;

  /// Tạo trạng thái hoạt ảnh sóng âm.
  @override
  State<_Wave> createState() => _WaveState();
}

class _WaveState extends State<_Wave> with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  /// Đồng bộ hoạt ảnh với tùy chọn hệ thống.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  /// Đồng bộ hoạt ảnh với trạng thái ghi âm.
  @override
  void didUpdateWidget(_Wave old) {
    super.didUpdateWidget(old);
    _sync();
  }

  /// Chạy sóng âm khi đang thu và hệ thống cho phép hiệu ứng.
  void _sync() {
    final move = widget.active && !MediaQuery.disableAnimationsOf(context);
    if (move && !_anim.isAnimating) {
      unawaited(_anim.repeat(reverse: true));
    } else if (!move && _anim.isAnimating) {
      _anim
        ..stop()
        ..value = 0;
    }
  }

  /// Hủy bộ nghe và giải phóng tài nguyên khi đóng thành phần.
  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  /// Dựng sóng âm trang trí theo nhịp hoạt ảnh.
  @override
  Widget build(BuildContext context) {
    final c = HinaColors.of(context);
    return ExcludeSemantics(
      child: SizedBox(
        height: 76,
        child: AnimatedBuilder(
          animation: _anim,
          builder: (context, _) => Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < 21; i++)
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  width: 4,
                  // Lệch pha theo vị trí, giống nth-child(2n/3n) trong prototype.
                  height: widget.active
                      ? 13 +
                          36 *
                              (0.5 +
                                  0.5 *
                                      math.sin(
                                          2 * math.pi * (_anim.value + i / 7)))
                      : 13,
                  decoration: BoxDecoration(
                      color: c.accent, borderRadius: BorderRadius.circular(5)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
