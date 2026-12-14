import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hina_mobile/app/prefs.dart';
import 'package:hina_mobile/app/routes.dart';
import 'package:hina_mobile/app/theme.dart';
import 'package:hina_mobile/modules/camera/view.dart';
import 'package:hina_mobile/modules/home/view.dart';
import 'package:hina_mobile/modules/intro/view.dart';
import 'package:hina_mobile/modules/permission/view.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/modules/settings/view.dart';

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

  /// Đăng ký bộ nghe và khởi tạo trạng thái khi mở màn.
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _prefs.addListener(_syncVoice);
    _syncVoice();
    _c.onSafetyPreferenceChanged = (enabled) => _prefs.safetyEnabled = enabled;
    // Lần đầu: để màn Giới thiệu/Cấp quyền gọi start(), tránh app tự đọc lời xin quyền.
    if (_onboarded) unawaited(_c.start(askIfMissing: true));
  }

  void _syncVoice() {
    _c.safetyEnabled = _prefs.safetyEnabled;
  }

  /// Hủy bộ nghe và giải phóng tài nguyên khi đóng thành phần.
  @override
  void dispose() {
    _c.onSafetyPreferenceChanged = null;
    WidgetsBinding.instance.removeObserver(this);
    _prefs.removeListener(_syncVoice);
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

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _prefs,
      builder: (context, _) => MaterialApp(
        title: 'Hina',
        theme: hinaTheme(),
        home: _onboarded
            ? HomeScreen(controller: _c)
            : OnboardingScreen(prefs: _prefs, controller: _c),
        routes: {
          Routes.home: (_) => HomeScreen(controller: _c),
          Routes.permissions: (_) =>
              PermissionsScreen(permissions: _c.permissions, controller: _c),
          Routes.camera: (_) => CameraScreen(controller: _c),
          Routes.settings: (_) => SettingsScreen(prefs: _prefs),
        },
      ),
    );
  }
}
