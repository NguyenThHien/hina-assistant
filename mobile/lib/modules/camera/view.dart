import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hina_mobile/app/routes.dart';
import 'package:hina_mobile/modules/camera/preview.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/shared/widgets/button.dart';
import 'package:hina_mobile/shared/widgets/heading.dart';
import 'package:hina_mobile/shared/widgets/page.dart';

class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key, required this.controller});
  final SessionController controller;

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> {
  /// Hiện màn hình trước khi mở thiết bị để người dùng thấy tiến trình ngay.
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.controller.isActive) {
        unawaited(widget.controller.startNewSession());
      }
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final c = widget.controller;
          return HinaPage(
            route: Routes.camera,
            actions: [
              if (c.state == SessionState.needsPermission ||
                  c.state == SessionState.permissionBlocked)
                HinaButton('Cấp quyền camera và micro',
                    onPressed: () => goTo(context, Routes.permissions))
              else if (c.state == SessionState.error)
                HinaButton('Kiểm tra lại', onPressed: c.retryReadiness)
              else if (!c.isActive)
                HinaButton('Bắt đầu', onPressed: c.startNewSession)
              else
                HinaButton('Hỏi Hina',
                    onPressed: () => goTo(context, Routes.home)),
            ],
            children: [
              const SizedBox(height: 14),
              const HinaHeading('Hina đang nhìn cùng bạn.',
                  hint: 'Hướng camera đến điều bạn muốn quan sát.'),
              const SizedBox(height: 18),
              CameraPreviewPanel(camera: c.camera),
              const SizedBox(height: 12),
              Semantics(
                liveRegion: c.state != SessionState.listening,
                child: Text(c.message,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 14, height: 1.5)),
              ),
            ],
          );
        },
      );
}
