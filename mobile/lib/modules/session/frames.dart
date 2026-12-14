import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hina_mobile/modules/camera/service.dart';
import 'package:hina_mobile/modules/session/context.dart';

/// Chụp và gửi khung hình: định kỳ cho cảnh báo, và một khung cho mỗi yêu cầu.
class FrameSender {
  FrameSender(this._s);

  final SessionContext _s;
  Timer? _timer;
  Future<void>? _task;
  bool _capturing = false;

  void start() {
    _timer?.cancel();
    if (!_s.activated) return;
    // Cảnh báo tắt thì chỉ gửi ảnh khi Server đang xử lý một yêu cầu.
    _timer = Timer.periodic(_s.timing.frameInterval, (_) {
      if (_s.safetyEnabled || _s.pendingId != null) unawaited(send());
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Dùng chung lượt chụp đang chạy để tránh chụp chồng.
  Future<void> send() {
    if (_task case final task?) return task;
    final task = _sendOne();
    _task = task;
    return task.whenComplete(() => _task = null);
  }

  Future<void> _sendOne() async {
    if (_capturing ||
        !_s.network.isConnected ||
        !_s.active ||
        !_s.activated ||
        _s.paused) {
      return;
    }
    final generation = _s.generation;
    _capturing = true;
    try {
      final capturedAt = _s.clock();
      final image = await captureOrNull();
      if (image == null ||
          !_s.active ||
          generation != _s.generation ||
          _s.paused) {
        return;
      }
      final source = _s.camera;
      final actualTime = source is CameraFrameSource
          ? (source as CameraFrameSource).capturedAt
          : null;
      // Mã 0: khung hình chỉ dùng cho cảnh báo.
      _s.network.sendImage(_s.frameFor ?? 0, image,
          capturedAt: actualTime ?? capturedAt);
      _s.frameFor = null;
    } finally {
      _capturing = false;
    }
  }

  Future<Uint8List?> captureOrNull() async {
    try {
      return await _s.camera.capture();
    } catch (_) {
      return null;
    }
  }
}
