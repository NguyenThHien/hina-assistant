import 'dart:async';

import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/request/deadline.dart';
import 'package:hina_mobile/modules/session/context.dart';
import 'package:hina_mobile/modules/session/state.dart';

/// Máy chủ hỏi lại khi chưa rõ yêu cầu: đọc câu hỏi rồi chờ trả lời.
class Clarification {
  Clarification(this._s);

  final SessionContext _s;
  NluPromptEvent? prompt;
  bool _awaiting = false;
  final _seen = <int>{};

  /// Hạn trả lời, dùng chung với câu hỏi bật cảnh báo.
  ResponseDeadline? deadline;

  /// Mã yêu cầu đang chờ người dùng trả lời.
  int? get awaitingId => _awaiting ? prompt?.requestId : null;

  void stopWaiting() {
    _awaiting = false;
    deadline?.cancel();
  }

  Future<void> ask(NluPromptEvent next) async {
    if ((!_s.turn.pending.contains(next.requestId) &&
            next.requestId != _s.pendingId) ||
        _s.state == SessionState.listening ||
        (next.promptId != null && !_seen.add(next.promptId!)) ||
        (next.promptId == null && prompt != null)) {
      return;
    }
    _s.pendingId = next.requestId;
    _s.turn.pending.accepted(next.requestId);
    _s.turn.pending.suspend(next.requestId);
    deadline?.cancel();
    prompt = next;
    _awaiting = false;
    _s.set(SessionState.speaking, next.message);
    if (!await _speakPrompt(next)) return;
    _awaiting = true;
    _s.set(SessionState.ready, next.message);
    deadline = ResponseDeadline(
        _s.timing.clarificationResponseTimeout, () => _onNoAnswer(next));
  }

  /// Đọc câu hỏi với micro đóng, rồi mở lại micro. Sai nếu câu hỏi đã bị thay.
  Future<bool> _speakPrompt(NluPromptEvent next) async {
    bool replaced() => !identical(prompt, next);
    try {
      // Dừng VAD để bộ đệm trước kích hoạt không giữ giọng của Hina.
      await _s.voice?.stop();
      if (replaced()) return false;
      _s.speech.result(next.message);
      await _s.speech.whenIdle;
      if (!_s.active ||
          _s.paused ||
          _s.disposed ||
          replaced() ||
          _s.pendingId != next.requestId) {
        return false;
      }
      if (!_s.network.isConnected) {
        _s.connection.onDisconnected();
        return false;
      }
      await _s.voice?.start();
    } on Exception {
      if (!replaced()) cancel('Không thu được âm thanh. Hãy thử lại.');
      return false;
    }
    return !replaced();
  }

  void _onNoAnswer(NluPromptEvent asked) {
    if (!_s.active ||
        !_awaiting ||
        !identical(prompt, asked) ||
        _s.pendingId != asked.requestId) {
      return;
    }
    if (!_s.network.isConnected) {
      _s.connection.onDisconnected();
      return;
    }
    _awaiting = false;
    _s.network.sendControl({
      'type': asked.code == 'TARGET_CONFIRMATION_REQUIRED'
          ? 'CONFIRMATION_TIMEOUT'
          : 'CLARIFICATION_TIMEOUT',
      'request_id': asked.requestId,
      if (asked.promptId != null) 'prompt_id': asked.promptId!,
    });
    _s.set(SessionState.processing, 'Đang xử lý yêu cầu.');
    _s.turn.pending.start(asked.requestId);
  }

  void cancel(String message) {
    if (_s.pendingId case final id?) {
      _s.network.sendControl({'type': 'cancel', 'request_id': id});
    }
    _s.turn.clear();
    _s.listening.cancelTimeLimit();
    _s.listenId = _s.frameFor = null;
    _s.set(SessionState.ready, message);
    _s.announce(message);
  }

  /// Quên câu hỏi đang treo và mở lại micro nếu trước đó đã đóng để đọc nó.
  void close() {
    final hadPrompt = prompt != null;
    deadline?.cancel();
    prompt = null;
    _seen.clear();
    _awaiting = false;
    if (hadPrompt) unawaited(_resumeVoice());
  }

  Future<void> _resumeVoice() async {
    final generation = _s.generation;
    await Future<void>.delayed(Duration.zero);
    await _s.speech.whenIdle;
    if (!_s.active ||
        _s.paused ||
        _s.disposed ||
        generation != _s.generation ||
        prompt != null) {
      return;
    }
    try {
      await _s.voice?.start();
    } on Exception {
      _s.fail('Không thu được âm thanh. Hãy thử lại.');
    }
  }

  void dispose() => deadline?.cancel();
}
