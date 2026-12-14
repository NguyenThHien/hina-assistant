import 'dart:async';

import 'package:flutter/services.dart';
import 'package:hina_mobile/modules/camera/service.dart';
import 'package:hina_mobile/modules/network/failure.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/session/context.dart';
import 'package:hina_mobile/modules/session/messages.dart';
import 'package:hina_mobile/modules/session/state.dart';
import 'package:hina_mobile/shared/device/probe.dart';
import 'package:hina_mobile/shared/device/recovery.dart';

/// Kiểm tra quyền, thiết bị, mạng và máy chủ trước và trong phiên.
class ReadinessCheck {
  ReadinessCheck(this._s);

  final SessionContext _s;
  bool _checking = false;
  Completer<bool>? _done;
  bool _devicesReady = false;
  bool _wasReady = false;
  bool _lostReady = false; // đã từng sẵn sàng rồi mất điều kiện
  Timer? _timer;

  Future<void> start() async {
    await refresh(force: true);
    _timer ??= Timer.periodic(
        _s.timing.policy
            .duration('readiness_poll_interval_s', const Duration(seconds: 5)),
        (_) => unawaited(_poll()));
  }

  Future<void> retry() async {
    _devicesReady = false;
    await refresh(force: true);
  }

  Future<String> askPermissionMessage() async {
    final missing = [
      for (final (name, permission) in [
        ('camera', AppPermission.camera),
        ('micro', AppPermission.microphone),
      ])
        if (await _s.permissions.statusOf(permission) !=
            PermissionResult.granted)
          name,
    ];
    return 'Vui lòng cấp quyền truy cập ${missing.join(' và ')} để sử dụng Hina.';
  }

  Future<bool> refresh({bool force = false}) async {
    if (_s.paused || _s.disposed) return false;
    if (_checking) return force ? await _done!.future : _wasReady;
    if (_s.active) return true;
    _checking = true;
    final done = _done = Completer<bool>();
    try {
      return await _checkAll(force);
    } catch (error) {
      _report(error);
      return false;
    } finally {
      _checking = false;
      if (!done.isCompleted) {
        done.complete(_wasReady && !_s.paused && !_s.disposed);
      }
    }
  }

  Future<bool> _checkAll(bool force) async {
    if (await _s.connectivity?.check() == false) {
      throw const NetworkFailure('OFFLINE',
          'Không có kết nối Internet. Vui lòng kiểm tra Wi-Fi hoặc dữ liệu di động.');
    }
    final permission = await _s.permissions.check();
    if (permission != PermissionResult.granted) {
      _lostReady = _lostReady || _wasReady;
      _wasReady = false;
      _s.set(
          permission == PermissionResult.permanentlyDenied
              ? SessionState.permissionBlocked
              : SessionState.needsPermission,
          permissionDeniedMessage);
      return false;
    }
    if (!_devicesReady) {
      await _checkDevices(
          showProgress: force || _s.state != SessionState.error);
    }
    return _checkServer(force);
  }

  Future<void> _checkDevices({required bool showProgress}) async {
    for (final (name, device, release)
        in <(String, Object?, Future<void> Function())>[
      ('camera', _s.camera, _s.camera.stop),
      (
        'micro',
        _s.voice,
        () async {
          await _s.voice?.stop();
        }
      ),
      ('thiết bị phát âm thanh', _s.playback, _s.playback.stop),
    ]) {
      if (device is DeviceProbe) {
        if (showProgress && _s.state != SessionState.listening) {
          _s.set(SessionState.init,
              'Đang kiểm tra $name. Vui lòng giữ thiết bị ổn định.');
        }
        await recoverDevice(name, device.check,
            release: release,
            attempts: _s.timing.deviceAttempts,
            timeout: _s.timing.deviceTimeout);
      }
    }
    _devicesReady = true;
  }

  Future<bool> _checkServer(bool force) async {
    if (_s.state != SessionState.listening &&
        (force || (!_wasReady && _s.state != SessionState.error))) {
      _s.set(SessionState.init, readinessConnectingMessage);
    }
    // Chỉ đọc "đang kết nối" khi Server chậm thật, không phải mỗi lần kiểm tra.
    final slow = force
        ? Timer(const Duration(seconds: 3),
            () => _s.announce(readinessConnectingMessage))
        : null;
    final Map<String, dynamic> result;
    try {
      result = await _s.network.checkReadiness(safetyEnabled: _s.safetyEnabled);
    } finally {
      slow?.cancel();
    }
    if (result['client_policy'] is Map) {
      _s.timing.policy
          .update(Map<String, dynamic>.from(result['client_policy'] as Map));
    }
    if (_s.paused || _s.disposed || _s.active) return false;
    if (result['ready'] != true || result['accepting_sessions'] != true) {
      throw const NetworkFailure(
          'SERVER_BUSY', 'Hệ thống đang quá tải. Vui lòng thử lại sau.');
    }
    // Trước phiên máy chủ chưa thấy ảnh nào nên có thể không nói gì về cảnh báo.
    await _becomeReady(result['safety_available'] as bool?);
    return true;
  }

  Future<void> _becomeReady(bool? safety) async {
    final changed = !_wasReady || _s.state == SessionState.error;
    final safetyChanged = safety != null &&
        _wasReady &&
        _s.safetyEnabled &&
        _s.safetyAvailable != safety;
    final text = _s.safetyEnabled && safety == false
        ? sessionReadyWithoutSafetyMessage
        : (_lostReady ? sessionReadyAgainMessage : sessionReadyMessage);
    _wasReady = true;
    _lostReady = false;
    _s.safetyAvailable = safety;
    // Giữ câu đang hiện nếu không có gì thay đổi, tránh giao diện nhảy chữ.
    if (!_s.active &&
        _s.state != SessionState.listening &&
        (changed || safetyChanged || _s.state != SessionState.ready)) {
      _s.set(SessionState.ready, text);
    }
    if (changed || safetyChanged) _s.announce(text);
    await _s.voice?.start();
  }

  void _report(Object error) {
    _lostReady = _lostReady || _wasReady;
    _wasReady = false;
    final text = _problem(error);
    if (_s.message != text) _s.fail(text);
    if (error is DeviceUnavailable) {
      _devicesReady = false;
      // Rung chỉ là tín hiệu bổ sung, không chặn nút kiểm tra lại.
      unawaited(HapticFeedback.vibrate().catchError((Object _) {}));
    }
  }

  String _problem(Object error) => switch (error) {
        NetworkFailure(code: 'OFFLINE') when _lostReady =>
          readinessInternetLostMessage,
        NetworkFailure(code: 'SERVER_UNAVAILABLE') when _lostReady =>
          readinessServerLostMessage,
        DeviceUnavailable(:final device) when _lostReady =>
          '$device không khả dụng. Vui lòng kiểm tra.',
        NetworkFailure(:final message) => message,
        DeviceUnavailable(:final message) => message,
        _ => 'Không thể kiểm tra điều kiện hoạt động. Vui lòng thử lại.',
      };

  /// Kiểm tra định kỳ: ngoài phiên thì hỏi máy chủ, trong phiên thì thử thiết bị.
  Future<void> _poll() async {
    if (_s.paused || _s.disposed || _s.connection.stopping) return;
    if (!_s.active) {
      await refresh();
      return;
    }
    try {
      await _probeSessionDevices();
    } catch (error) {
      _devicesReady = false;
      await _s.connection.stop(error is DeviceUnavailable
          ? '${error.message} Phiên hỗ trợ sẽ kết thúc.'
          : 'Thiết bị không khả dụng. Vui lòng kiểm tra.');
    }
  }

  Future<void> _probeSessionDevices() async {
    if (await _s.permissions.check() != PermissionResult.granted) {
      _devicesReady = false;
      await _s.connection
          .stop('Quyền camera hoặc micro không khả dụng. Vui lòng kiểm tra.');
      return;
    }
    // Khi Hina đang đọc, hệ thống tạm dừng micro nên phép kiểm tra sẽ báo sai.
    if (!_s.activated ||
        _s.connection.activating ||
        _s.state == SessionState.listening ||
        _s.speech.isSpeaking) {
      return;
    }
    final input = _s.voice;
    if (input is DeviceProbe) {
      await recoverDevice('micro', (input as DeviceProbe).check,
          release: () async {
        await _s.voice?.stop();
      }, attempts: _s.timing.deviceAttempts, timeout: _s.timing.deviceTimeout);
      await _s.voice?.start();
    }
    final camera = _s.camera;
    if (camera is CameraFrameSource) {
      await recoverDevice('camera', () async {
        await camera.start();
        final image = await camera.capture();
        final at = (camera as CameraFrameSource).capturedAt;
        if (image == null ||
            at == null ||
            _s.clock().difference(at) >
                _s.timing.policy
                    .duration('image_max_age_s', const Duration(seconds: 1))) {
          throw const DeviceUnavailable('camera');
        }
      },
          release: camera.stop,
          attempts: _s.timing.deviceAttempts,
          timeout: _s.timing.deviceTimeout);
    }
  }

  void dispose() => _timer?.cancel();
}
