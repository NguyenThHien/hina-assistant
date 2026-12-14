import 'package:flutter/material.dart';
import 'package:hina_mobile/app/routes.dart';
import 'package:hina_mobile/modules/camera/preview.dart';
import 'package:hina_mobile/modules/home/talk_button.dart';
import 'package:hina_mobile/modules/home/touch_area.dart';
import 'package:hina_mobile/modules/session/controller.dart';
import 'package:hina_mobile/shared/widgets/button.dart';
import 'package:hina_mobile/shared/widgets/card.dart';
import 'package:hina_mobile/shared/widgets/page.dart';

/// Trang chủ: trạng thái Hina, camera trực tiếp, chạm để nói và giữ 5 giây để kết thúc.
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.controller});

  final SessionController controller;

  String get _headline => switch (controller.state) {
        SessionState.init => 'Đang chuẩn bị',
        SessionState.needsPermission ||
        SessionState.permissionBlocked =>
          'Cần cấp quyền',
        SessionState.listening => 'Đang ghi âm',
        SessionState.processing => 'Đang xử lý',
        SessionState.speaking => 'Đang đọc',
        SessionState.disconnected => 'Đang kết nối lại',
        SessionState.error => 'Chưa sẵn sàng',
        SessionState.ready ||
        SessionState.ended when !controller.isActive =>
          'Sẵn sàng',
        SessionState.ready || SessionState.ended => 'Bạn cứ nói nhé',
      };

  /// Một hành động chính cho mỗi trạng thái.
  TalkButton _mainButton(BuildContext context) {
    final (icon, label, action) = switch (controller.state) {
      SessionState.needsPermission || SessionState.permissionBlocked => (
          Icons.lock_open,
          'Cấp quyền',
          () => goTo(context, Routes.permissions)
        ),
      SessionState.init => (Icons.hourglass_empty, 'Đang chuẩn bị', null),
      SessionState.disconnected => (Icons.sync, 'Đang kết nối lại', null),
      SessionState.error => (
          Icons.refresh,
          'Kiểm tra lại',
          controller.retryReadiness
        ),
      SessionState.listening => (
          Icons.arrow_upward,
          'Gửi',
          controller.toggleListening
        ),
      _ when !controller.isActive => (
          Icons.play_arrow,
          'Bắt đầu',
          controller.startNewSession
        ),
      SessionState.processing => (
          Icons.hourglass_top,
          'Đang xử lý',
          controller.toggleListening
        ),
      SessionState.speaking => (
          Icons.mic,
          'Ngắt và nói',
          controller.toggleListening
        ),
      _ => (Icons.mic, 'Bấm để nói', controller.toggleListening),
    };
    return TalkButton(
        icon: icon,
        label: label,
        onPressed: action,
        listening: controller.state == SessionState.listening);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => TouchArea(
          onTap: controller.isActive ? controller.toggleListening : null,
          onHold: controller.isActive ? controller.requestEndSession : null,
          child: HinaPage(
            route: Routes.home,
            pinActions: true,
            fill: CameraPreviewPanel(
                camera: controller.camera, height: double.infinity),
            actions: [
              if (controller.confirmationRequired) ...[
                HinaButton('Có, kết thúc phiên',
                    onPressed: () => controller.confirmEndSession(true)),
                HinaButton('Không, tiếp tục',
                    kind: ButtonKind.secondary,
                    onPressed: () => controller.confirmEndSession(false)),
              ] else ...[
                Center(child: _mainButton(context)),
                if (controller.isActive)
                  HinaButton('Kết thúc',
                      kind: ButtonKind.secondary,
                      onPressed: controller.requestEndSession),
              ],
            ],
            children: [
              // Lời Hina đứng trước camera để luôn nằm trong màn hình đầu tiên.
              Semantics(
                header: true,
                child: Text(_headline,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 24, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(height: 12),
              HinaCard(
                padding: const EdgeInsets.all(16),
                child: Semantics(
                  // TalkBack đọc lúc đang thu thì giọng của nó lọt vào câu nói.
                  liveRegion: controller.state != SessionState.listening,
                  child: Text(controller.message,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 17, height: 1.6)),
                ),
              ),
              if (controller.state == SessionState.listening)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('Ngừng nói khoảng 1,5 giây là Hina tự gửi.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 15)),
                ),
            ],
          ),
        ),
      );
}
