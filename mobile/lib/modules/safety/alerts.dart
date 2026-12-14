import 'dart:async';

import 'package:flutter/services.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/session/context.dart';
import 'package:hina_mobile/modules/session/messages.dart';

/// Đọc cảnh báo nguy hiểm và báo khi khả năng cảnh báo thay đổi.
class SafetyAlerts {
  SafetyAlerts(this._s);

  final SessionContext _s;
  final _seen = <String>{};
  final _trackEpochs = <String, int>{};
  String? _activeTrack;
  String? _activeId;
  Timer? _expiry;
  String? _lastKey;
  DateTime? _lastAt;
  Timer? _settle;
  bool _outageSpoken = false; // mỗi phiên chỉ nhắc gián đoạn cảnh báo một lần
  String? _lastStatusCode;
  DateTime? _weakNetworkSince;
  bool _weakNetwork = false;

  double get _now => _s.clock().millisecondsSinceEpoch / 1000;

  /// Áp dụng lựa chọn trong Cài đặt: thu hồi cảnh báo rồi báo cho máy chủ.
  void setEnabled(bool value) {
    if (_s.safetyEnabled == value) return;
    _s.safetyEnabled = value;
    _outageSpoken = false;
    _s.network.configureSession(safetyEnabled: value);
    if (_s.activated) _s.frames.start();
    if (!value) _silence();
    if (_s.network.isConnected) unawaited(_sendPreference(value));
  }

  /// Server chỉ bật được cảnh báo khi đã có ảnh mới, mà lúc tắt app không gửi ảnh.
  Future<void> _sendPreference(bool value) async {
    if (value) await _s.frames.send();
    if (_s.safetyEnabled != value || !_s.network.isConnected) return;
    _s.network.sendControl({'type': 'SAFETY_ENABLED', 'enabled': value});
  }

  void onAlert(AlertEvent a) {
    if (!_s.safetyEnabled) return;
    if (a.eventId != null && a.expiresAt != null && _now >= a.expiresAt!) {
      return;
    }
    if (_isRepeat(a)) return;
    final deadline = _s.clarification.deadline;
    final epoch = _trackEpochs[a.trackId] ?? 0;
    // Kiểm tra lại khi đến lượt phát, vì cảnh báo vừa có thể đang chờ cảnh báo cao.
    bool valid() =>
        _s.active &&
        _s.safetyEnabled &&
        (a.trackId == null || (_trackEpochs[a.trackId] ?? 0) == epoch) &&
        (a.expiresAt == null || _now < a.expiresAt!);
    // Chỉ xác nhận PLAYING khi bộ phát thật sự bắt đầu phát cảnh báo còn hiệu lực.
    void started() {
      _onStarted(a);
      deadline?.pause();
    }

    if (a.level == 'danger') {
      _s.speech.danger(a.speech, isValid: valid, onStarted: started);
    } else {
      _s.speech.warning(a.speech, isValid: valid, onStarted: started);
    }
    unawaited(_s.speech.whenIdle.then((_) {
      _expiry?.cancel();
      _activeId = null;
      if (identical(_s.clarification.deadline, deadline)) deadline?.resume();
    }));
  }

  bool _isRepeat(AlertEvent a) {
    final key = '${a.level}/${a.label}/${a.direction}';
    final eventKey = a.eventId ?? key;
    if (a.level == 'clear') {
      _seen.remove(eventKey);
      return true;
    }
    if (!_seen.add(eventKey)) return true;
    if (_seen.length > 128) _seen.remove(_seen.first);
    final now = _s.clock();
    final last = _lastAt;
    if (a.expiresAt == null &&
        key == _lastKey &&
        last != null &&
        now.difference(last) < _s.timing.alertCooldown) {
      return true;
    }
    _lastKey = key;
    _lastAt = now;
    return false;
  }

  void _onStarted(AlertEvent a) {
    _activeTrack = a.trackId;
    _activeId = a.eventId;
    if (a.eventId != null) {
      _s.network.sendControl(
          {'type': 'SAFETY_ACK', 'alert_id': a.eventId!, 'state': 'PLAYING'});
    }
    unawaited(HapticFeedback.vibrate().catchError((Object _) {}));
    _expiry?.cancel();
    if (a.expiresAt == null) return;
    _expiry = Timer(
        Duration(microseconds: ((a.expiresAt! - _now) * 1000000).ceil()), () {
      _activeTrack = null;
      _activeId = null;
      unawaited(_s.speech.cancelAlert());
    });
  }

  void onClear(AlertClearEvent a) {
    if (a.trackId != null) {
      _trackEpochs.update(a.trackId!, (value) => value + 1, ifAbsent: () => 1);
    }
    if (_trackEpochs.length > 128) _trackEpochs.remove(_trackEpochs.keys.first);
    if (a.trackId == _activeTrack || (a.trackId == null && a.eventId == null)) {
      _silence();
    }
    if (a.eventId == null) {
      _seen.clear();
    } else {
      _seen.remove(a.eventId);
    }
  }

  void _silence() {
    _expiry?.cancel();
    _activeTrack = null;
    unawaited(_s.speech.cancelAlert());
  }

  void reportPlaybackError() {
    if (_activeId == null) return;
    _s.network
        .sendControl({'type': 'SAFETY_PLAYBACK_ERROR', 'alert_id': _activeId!});
  }

  void onStatus(SafetyStatusEvent status) {
    if (!_s.safetyEnabled ||
        (_s.safetyAvailable == status.available &&
            (status.code == null || status.code == _lastStatusCode))) {
      return;
    }
    _s.safetyAvailable = status.available;
    _lastStatusCode = status.code;
    _cancelSettle();
    if (!status.available) _reportOutage(status.message);
  }

  void onSessionStatus(SessionStatusEvent status) {
    _s.safetyAvailable = status.safetyAvailable;
    _trackNetworkQuality(status.frameDelayMs);
    _announceChange();
  }

  /// Ảnh đến trễ liên tục thì tạm dừng cảnh báo; ổn định lại thì bật và báo.
  void _trackNetworkQuality(double? delayMs) {
    if (!_s.safetyEnabled || delayMs == null) return;
    final limit = _s.timing.policy.number('safety_frame_max_age_s', .5) * 1000;
    if (delayMs > limit) {
      _weakNetworkSince ??= _s.clock();
      if (!_weakNetwork &&
          _s.clock().difference(_weakNetworkSince!) >=
              _s.timing.policy.duration(
                  'weak_network_after_s', const Duration(seconds: 5))) {
        _weakNetwork = true;
        _s.network.sendControl({'type': 'SAFETY_ENABLED', 'enabled': false});
        _reportOutage(sessionWeakNetworkMessage);
      }
      return;
    }
    _weakNetworkSince = null;
    if (!_weakNetwork) return;
    _weakNetwork = false;
    _s.network.sendControl({'type': 'SAFETY_ENABLED', 'enabled': true});
  }

  void markOutageSpoken() => _outageSpoken = true;

  /// Chỉ nói lần đầu; hoạt động lại rồi gián đoạn tiếp thì im lặng cho đỡ phiền.
  void _reportOutage(String text) {
    if (_outageSpoken) return;
    _outageSpoken = true;
    _s.speech.warning(text);
  }

  /// Chờ một nhịp để Server kịp gửi lý do cụ thể, tránh đọc hai câu cho một sự cố.
  void _announceChange() {
    bool lost() =>
        _s.activated &&
        _s.safetyEnabled &&
        !_weakNetwork &&
        !_outageSpoken &&
        _s.safetyAvailable != true;
    if (!lost()) {
      _cancelSettle();
      return;
    }
    _settle ??= Timer(_s.timing.safetyStatusSettle, () {
      _settle = null;
      if (lost()) _reportOutage(sessionSafetyUnavailableMessage);
    });
  }

  void _cancelSettle() {
    _settle?.cancel();
    _settle = null;
  }

  void restartNetworkTiming() {
    _weakNetworkSince = null;
    _cancelSettle();
  }

  void resetForSession() {
    _seen.clear();
    _trackEpochs.clear();
    _lastStatusCode = null;
    _outageSpoken = false;
    _weakNetwork = false;
    restartNetworkTiming();
    _lastKey = null;
    _lastAt = null;
  }

  /// Phiên đóng: bỏ cảnh báo đang phát và đang chờ.
  void stopAlerts() {
    _expiry?.cancel();
    _weakNetwork = false;
    restartNetworkTiming();
    _activeTrack = null;
    _activeId = null;
  }

  void dispose() {
    _expiry?.cancel();
    _settle?.cancel();
  }
}
