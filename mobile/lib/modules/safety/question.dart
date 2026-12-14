import 'dart:async';

import 'package:hina_mobile/modules/request/deadline.dart';
import 'package:hina_mobile/modules/session/context.dart';
import 'package:hina_mobile/modules/session/messages.dart';
import 'package:hina_mobile/modules/session/state.dart';

/// Hỏi người dùng có muốn bật cảnh báo không khi phiên mở với cảnh báo đang tắt.
class SafetyQuestion {
  SafetyQuestion(this._s);

  static const _question = 'Bạn có muốn bật cảnh báo nguy hiểm không?';
  static const _stillOff = 'Cảnh báo nguy hiểm vẫn tắt';

  final SessionContext _s;
  bool offered = false;
  bool asking = false;
  int _round = 0;

  void offer() {
    _round = 0;
    offered = true;
    offerIfIdle();
  }

  void offerIfIdle() {
    if (!offered ||
        !_s.activated ||
        _s.pendingId != null ||
        _s.state == SessionState.listening) {
      return;
    }
    offered = false;
    unawaited(_ask());
  }

  Future<void> _ask() async {
    if (!_s.active || !_s.activated || _s.safetyEnabled) return;
    if (++_round > 2) {
      asking = false;
      _s.speech.result(_stillOff);
      return;
    }
    asking = true;
    await _s.voice?.stop();
    _s.speech.result('$_question Hãy bấm nút rồi nói Có hoặc Không.');
    await _s.speech.whenIdle;
    if (!_s.active || !asking || _s.paused) return;
    await _s.voice?.start();
    _s.set(SessionState.ready, _question);
    _s.clarification.deadline?.cancel();
    _s.clarification.deadline = ResponseDeadline(
        _s.timing.policy.duration(
            'safety_enable_answer_timeout_s', const Duration(seconds: 8)),
        () => unawaited(_ask()));
  }

  void onChoice(Map<String, dynamic> data) {
    final id = data['request_id'];
    if (id is! int || !_s.turn.pending.contains(id) || !asking) return;
    _s.turn.clear(requestId: id);
    if (data['choice'] == 'UNKNOWN') {
      unawaited(_ask());
      return;
    }
    asking = false;
    _s.safetyEnabled = data['safety_enabled'] == true;
    _s.safetyAvailable = data['safety_available'] == true;
    _s.network.configureSession(safetyEnabled: _s.safetyEnabled);
    _s.onSafetyPreferenceChanged?.call(_s.safetyEnabled);
    _s.frames.start();
    final text = !_s.safetyEnabled
        ? _stillOff
        : _s.safetyAvailable == true
            ? 'Đã bật cảnh báo nguy hiểm'
            : sessionSafetyUnavailableMessage;
    _s.set(SessionState.ready, text);
    _s.speech.result(text);
  }

  void reset() {
    asking = false;
    offered = false;
  }
}
