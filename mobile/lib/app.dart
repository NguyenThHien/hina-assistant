import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hina_mobile/prefs/app_prefs.dart';
import 'package:hina_mobile/session/session_controller.dart';
import 'package:hina_mobile/ui/camera_screen.dart';
import 'package:hina_mobile/ui/home_screen.dart';
import 'package:hina_mobile/ui/onboarding_screen.dart';
import 'package:hina_mobile/ui/permissions_screen.dart';
import 'package:hina_mobile/ui/record_screen.dart';
import 'package:hina_mobile/ui/settings_screen.dart';
import 'package:hina_mobile/ui/theme.dart';
import 'package:hina_mobile/ui/widgets.dart';

class HinaApp extends StatefulWidget {
  /// Nhận bộ điều phối phiên và tùy chọn dùng chung cho ứng dụng.
  const HinaApp({super.key, required this.controller, required this.prefs});

  final SessionController controller;
  final AppPrefs prefs;

  /// Tạo trạng thái theo dõi phiên và vòng đời ứng dụng.
  @override
  State<HinaApp> createState() => _HinaAppState();
}

class _HinaAppState extends State<HinaApp> with WidgetsBindingObserver {
  SessionController get _c => widget.controller;
  AppPrefs get _prefs => widget.prefs;
  late final bool _onboarded =
      _prefs.onboarded; // màn gốc chỉ chọn một lần lúc mở app
  final _nav = GlobalKey<NavigatorState>();

  /// Đăng ký bộ nghe và khởi tạo trạng thái khi mở màn.
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _prefs.addListener(_syncVoice);
    _c.addListener(_openRecordOnWake);
    _syncVoice();
    // Lần đầu: để màn Giới thiệu/Cấp quyền gọi start(), tránh app tự đọc lời xin quyền.
    if (_onboarded) unawaited(_c.start());
  }

  /// Áp dụng tùy chọn hướng dẫn giọng nói vào phiên.
  void _syncVoice() => _c.voiceGuide = _prefs.voiceGuide;

  /// VAD kích hoạt ở màn khác: mở màn Ghi âm (ô camera + đồng hồ thu).
  void _openRecordOnWake() {
    if (_c.state != SessionState.listening || RecordScreen.isOpen) return;
    unawaited(_nav.currentState?.pushNamed(Routes.record));
  }

  /// Hủy bộ nghe và giải phóng tài nguyên khi đóng thành phần.
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _prefs.removeListener(_syncVoice);
    _c.removeListener(_openRecordOnWake);
    _c.dispose();
    super.dispose();
  }

  /// Nhả thiết bị khi xuống nền; giữ phiên khi hộp thoại quyền chỉ làm mất tiêu điểm.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      unawaited(_c.pause());
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_c.resume());
    }
  }

  /// Dựng ứng dụng với giao diện, cỡ chữ và các tuyến màn hình.
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _prefs,
      builder: (context, _) => MaterialApp(
        title: 'Hina',
        navigatorKey: _nav,
        theme: hinaTheme(_prefs),
        // Cỡ chữ trong app nhân thêm với cỡ chữ hệ thống, không thay thế nó.
        builder: (context, child) {
          final mq = MediaQuery.of(context);
          final scale =
              mq.textScaler.scale(1) * _prefs.fontSize.px / FontSize.medium.px;
          return MediaQuery(
            data: mq.copyWith(textScaler: TextScaler.linear(scale)),
            child: child ?? const SizedBox.shrink(),
          );
        },
        home: _onboarded
            ? HomeScreen(controller: _c)
            : OnboardingScreen(prefs: _prefs, controller: _c),
        routes: {
          Routes.home: (_) => HomeScreen(controller: _c),
          Routes.permissions: (_) =>
              PermissionsScreen(permissions: _c.permissions, controller: _c),
          Routes.camera: (_) => CameraScreen(camera: _c.camera),
          Routes.record: (_) => RecordScreen(controller: _c),
          Routes.settings: (_) => SettingsScreen(prefs: _prefs),
        },
      ),
    );
  }
}
