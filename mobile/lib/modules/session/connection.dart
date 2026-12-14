import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hina_mobile/modules/camera/service.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/network/failure.dart';
import 'package:hina_mobile/modules/network/manager.dart';
import 'package:hina_mobile/modules/session/context.dart';
import 'package:hina_mobile/modules/session/messages.dart';
import 'package:hina_mobile/modules/session/state.dart';
import 'package:hina_mobile/shared/device/recovery.dart';

/// Mở, kích hoạt, khôi phục và đóng phiên hỗ trợ với máy chủ.
class Connection {
  Connection(this._s);

  final SessionContext _s;
  bool activating = false;
  bool stopping = false;

  /// Phiên đang được mở, để câu nói đầu tiên chờ xong rồi mới gửi.
  Future<void>? opening;
  Timer? _reminder;
  Timer? _internetLoss;

  Future<void> open() async {
    if (_s.active || stopping) {
      _s.announce(switch (_s.phase) {
        SupportSessionPhase.starting =>
          'Hina đang bắt đầu phiên hỗ trợ. Vui lòng chờ.',
        SupportSessionPhase.reconnecting =>
          'Hina đang khôi phục kết nối. Vui lòng chờ.',
        SupportSessionPhase.ending => sessionEndingMessage,
        _ => sessionActiveMessage,
      });
      return;
    }
    if (_s.paused || _s.disposed) return;
    if (!await _s.readiness.refresh(force: true)) return;
    if (_s.active || stopping || _s.paused || _s.disposed) return;
    final generation = _prepare();
    try {
      await Future.wait([
        recoverDevice('camera', _s.camera.start,
                release: _s.camera.stop,
                attempts: _s.timing.deviceAttempts,
                timeout: _s.timing.deviceTimeout)
            .then((_) {
          if (_s.active && generation == _s.generation) _s.cameraReady = true;
        }),
        _s.network.connect(),
      ]);
      if (!_s.active || generation != _s.generation) return;
      if (_s.network.isConnected) unawaited(onConnected());
    } catch (error) {
      if (generation != _s.generation) return;
      await stop(
          error is NetworkFailure
              ? error.message
              : error is DeviceUnavailable
                  ? '${error.message} Phiên hỗ trợ sẽ kết thúc.'
                  : 'Không thể bắt đầu phiên hỗ trợ. Vui lòng thử lại.',
          failed: true);
    }
  }

  /// Xóa dấu vết phiên trước và đánh dấu phiên mới đang mở.
  int _prepare() {
    _s.network.configureSession(safetyEnabled: _s.safetyEnabled);
    _s.phase = SupportSessionPhase.starting;
    _s.activated = false;
    _s.active = true;
    _s.responses.reset();
    _s.cameraReady = false;
    final generation = ++_s.generation;
    _s.deferredNotice = null;
    _s.safetyQuestion.offered = false;
    _s.safety.resetForSession();
    _s.frames.stop();
    _s.turn.clear();
    if (_s.state != SessionState.listening) {
      _s.set(SessionState.init, sessionStartingMessage);
      _s.announce(sessionStartingMessage);
    }
    return generation;
  }

  Future<void> onConnected() async {
    if (!_s.active || _s.paused || activating || _s.activated) return;
    activating = true;
    final generation = _s.generation;
    final restored = _s.phase == SupportSessionPhase.reconnecting;
    try {
      await _activate();
      // Trạng thái cảnh báo được phát ngay sau khi kích hoạt; chờ nó đến nơi.
      await Future<void>.delayed(Duration.zero);
      if (!_s.active || _s.paused || generation != _s.generation) return;
      _s.activated = true;
      _s.phase = SupportSessionPhase.active;
      _announceActivated(restored: restored);
      _s.frames.start();
      await _s.frames.send();
      await _s.turn.submitBuffered();
      if (!_s.safetyEnabled && _s.askToEnableSafety) _s.safetyQuestion.offer();
    } catch (error) {
      if (_s.active && generation == _s.generation) {
        await stop(
            error is NetworkFailure
                ? error.message
                : error is DeviceUnavailable
                    ? error.message
                    : 'Không thể kích hoạt phiên hỗ trợ. Vui lòng thử lại.',
            failed: true);
      }
    } finally {
      if (generation == _s.generation) activating = false;
    }
  }

  /// Gửi một ảnh và một mẫu micro để máy chủ kiểm tra rồi mở phiên.
  Future<void> _activate() async {
    if (!_s.cameraReady) {
      await recoverDevice('camera', _s.camera.start,
          release: _s.camera.stop,
          attempts: _s.timing.deviceAttempts,
          timeout: _s.timing.deviceTimeout);
      _s.cameraReady = true;
    }
    var inputs = await _validationInputs();
    await _s.network.activate(inputs.image, inputs.audio,
        capturedAt: inputs.capturedAt, refreshInputs: () async {
      inputs = await _validationInputs(newerThan: inputs.capturedAt);
      return inputs;
    });
  }

  Future<SessionValidationInputs> _validationInputs(
      {DateTime? newerThan}) async {
    final generation = _s.generation;
    Uint8List audio;
    try {
      audio = await _s.capture.validationSample(
          minimumBytes: _s.timing.policy
              .count('session_validation_audio_min_bytes', 320));
    } catch (_) {
      throw const DeviceUnavailable('micro');
    }
    final deadline = _s.clock().add(_s.timing.deviceTimeout);
    do {
      if (!_s.active ||
          _s.paused ||
          _s.disposed ||
          generation != _s.generation) {
        throw const NetworkFailure('CANCELLED', 'Phiên kiểm tra đã được hủy.');
      }
      final image = await _s.frames.captureOrNull();
      final source = _s.camera;
      final capturedAt = source is CameraFrameSource
          ? (source as CameraFrameSource).capturedAt
          : null;
      if (image != null &&
          (newerThan == null ||
              source is! CameraFrameSource ||
              (capturedAt != null && capturedAt.isAfter(newerThan)))) {
        return (
          image: image,
          audio: audio,
          capturedAt: capturedAt ?? _s.clock()
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    } while (_s.clock().isBefore(deadline));
    throw const DeviceUnavailable('camera');
  }

  void _announceActivated({required bool restored}) {
    // Lời mở phiên đã nói luôn là cảnh báo không dùng được.
    if (_s.safetyEnabled && _s.safetyAvailable != true) {
      _s.safety.markOutageSpoken();
    }
    _reminder?.cancel();
    final available = _s.safetyAvailable == true;
    final text = !_s.safetyEnabled
        ? (restored ? sessionReconnectedMessage : sessionSafetyDisabledMessage)
        : restored
            ? (available
                ? sessionRestoredMessage
                : sessionRestoredWithoutSafetyMessage)
            : (available
                ? sessionStartedMessage
                : sessionStartedWithoutSafetyMessage);
    if (_s.state == SessionState.listening) {
      _s.deferredNotice = text;
    } else {
      _s.set(SessionState.ready, text);
      _s.announce(text);
    }
  }

  void onReconnecting(String message) {
    if (_s.phase != SupportSessionPhase.starting) {
      onDisconnected(message: message);
      return;
    }
    if (_s.message == message) return;
    if (_s.state == SessionState.listening) {
      _s.deferredNotice = message;
      return;
    }
    _s.set(SessionState.init, message);
    _s.announce(message);
  }

  void onConnectivity(bool online) {
    _internetLoss?.cancel();
    if (online) {
      _s.network.updateConnectivity(true);
      if (!_s.active) unawaited(_s.readiness.refresh());
      return;
    }
    _internetLoss = Timer(
        _s.timing.policy
            .duration('internet_loss_grace_s', const Duration(seconds: 2)), () {
      if (_s.disposed || _s.paused) return;
      _s.network.updateConnectivity(false);
      if (_s.active) {
        onDisconnected(message: sessionInternetLostMessage, remind: true);
      } else {
        unawaited(_s.readiness.refresh());
      }
    });
  }

  void onDisconnected(
      {String message = sessionReconnectingMessage, bool remind = false}) {
    if (!_s.active) return;
    if (_s.state == SessionState.disconnected && !remind) {
      return; // mỗi lần retry hỏng lại phát sự kiện
    }
    _s.phase = SupportSessionPhase.reconnecting;
    _s.activated = false;
    activating = false;
    _s.generation++;
    _s.frames.stop();
    _s.turn.abandon();
    _s.responses.reset();
    _s.responses.forgetSync();
    _s.deferredNotice = null;
    // Server vẫn đang tắt cảnh báo nếu mạng yếu, nên giữ cờ để còn bật lại.
    _s.safety.restartNetworkTiming();
    _s.listenId = _s.frameFor = null;
    _s.responses.cancelFallback();
    _s.listening.cancelTimeLimit();
    unawaited(_s.capture.stop());
    unawaited(_s.speech.sayNow(message));
    _s.set(SessionState.disconnected, message);
    _reminder?.cancel();
    if (!remind) return;
    _reminder = Timer.periodic(
        _s.timing.policy.duration(
            'network_reminder_interval_s', const Duration(seconds: 15)), (_) {
      if (_s.active && !_s.activated) _s.announce(message);
    });
  }

  void onStatus(SessionStatusEvent event) {
    if ({'ENDED', 'EXPIRED'}.contains(event.state)) {
      unawaited(stop(event.state == 'EXPIRED'
          ? 'Phiên hỗ trợ không còn hiệu lực. Vui lòng bắt đầu phiên mới.'
          : sessionEndedMessage));
      return;
    }
    _s.safety.onSessionStatus(event);
  }

  /// Thu hồi mọi thứ của phiên rồi báo lý do; [failed] giữ màn lỗi để thử lại.
  Future<void> stop(String text, {bool failed = false}) async {
    if (stopping) return;
    stopping = true;
    final endState = failed ? SessionState.error : SessionState.ended;
    try {
      await _release();
      _s.set(endState, text);
      final failedToRelease = await _releaseDevices();
      if (!_s.paused && !_s.disposed) {
        final status = failedToRelease
            ? '$text Không giải phóng được một thiết bị. Hãy thử lại.'
            : text;
        _s.set(endState, status);
        unawaited(_s.speech.sayNow(status));
      }
    } finally {
      stopping = false;
      _s.phase = SupportSessionPhase.idle;
    }
  }

  Future<void> _release() async {
    _s.active = false;
    _s.safetyQuestion.reset();
    _s.deferredNotice = null;
    _s.activated = false;
    activating = false;
    _s.phase = SupportSessionPhase.ending;
    _reminder?.cancel();
    _s.safety.stopAlerts();
    _s.turn.pending.clear();
    _s.cameraReady = false;
    _s.responses.cancelFallback();
    await _s.speech.clear();
    _s.generation++;
    _s.confirmationRequired = false;
    _s.frames.stop();
    _s.turn.clear();
    _s.listening.cancelTimeLimit();
    _s.listenId = _s.frameFor = null;
  }

  Future<bool> _releaseDevices() async {
    var failed = false;
    Future<void> release(Future<void> Function() action) async {
      try {
        await action();
      } on Exception {
        failed = true;
      }
    }

    await release(() async {
      await _s.capture.stop();
    });
    await Future.wait([
      release(_s.network.endSession),
      release(_s.camera.stop),
      release(() async {
        await _s.voice?.stop();
      }),
    ]);
    if (!_s.paused && !_s.disposed) {
      await release(() async {
        await _s.voice?.start();
      });
    }
    return failed;
  }

  void dispose() {
    _internetLoss?.cancel();
    _reminder?.cancel();
  }
}
