import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/request/pending.dart';
import 'package:hina_mobile/modules/session/context.dart';
import 'package:hina_mobile/modules/session/messages.dart';
import 'package:hina_mobile/modules/session/state.dart';
import 'package:hina_mobile/modules/voice/playback.dart';

/// Yêu cầu đang chờ máy chủ: gửi âm thanh, hạn chờ và lỗi trả về.
class RequestTurn {
  RequestTurn(this._s);

  final SessionContext _s;
  late final pending = PendingRequests(
      requestTimeout: _s.timing.requestTimeout,
      receiptTimeout: _s.timing.audioReceiptTimeout,
      onTimeout: _onRequestTimeout,
      onReceiptTimeout: _onReceiptTimeout);
  Uint8List? _audio;
  int? _wireId;
  Map<String, Object>? _context;
  int _recovery = 0;
  Timer? _stillWorking;

  /// Câu vừa thu là yêu cầu mới, không phải câu trả lời cho điều Hina đang hỏi.
  bool get isNewRequest => _s.clarification.prompt == null && _context == null;

  /// Ghi lại câu sắp thu dùng để trả lời câu hỏi nào.
  void describeNext() {
    final prompt = _s.clarification.prompt;
    _context = _s.safetyQuestion.asking
        ? {'purpose': 'SAFETY_ENABLE'}
        : prompt?.confirmationId != null
            ? {
                'confirmation_id': prompt!.confirmationId!,
                'parent_request_id': prompt.requestId
              }
            : null;
  }

  Future<void> send(int id, Uint8List audio) async {
    _s.cue(Cue.sent);
    _s.set(SessionState.processing, sessionProcessingMessage);
    _s.announce(sessionProcessingMessage);
    _remindIfSlow();
    _s.listening.silentTurns = 0;
    _wireId = id;
    final root = _context?['parent_request_id'] as int? ?? id;
    _s.pendingId = root;
    pending.start(root);
    _s.clarification.prompt = null;
    _s.frameFor =
        id; // Lấy ảnh lúc nói xong, tránh xử lý ảnh cũ từ đầu lượt thu.
    _audio = audio;
    await submitBuffered();
  }

  /// Gửi bản thu khi phiên đã kích hoạt; nếu chưa thì giữ lại đến lúc đó.
  Future<void> submitBuffered() async {
    final id = _s.pendingId;
    if (!_s.active ||
        !_s.activated ||
        !_s.cameraReady ||
        !_s.network.isConnected ||
        _audio == null ||
        id == null) {
      return;
    }
    final generation = _s.generation;
    if (_s.frameFor != null) await _s.frames.send();
    final audio = _audio;
    if (!_s.active ||
        generation != _s.generation ||
        _s.pendingId != id ||
        audio == null) {
      return;
    }
    _audio = null;
    final wireId = _wireId ?? id;
    if (_context case final context?) {
      _s.network.sendControl(
          {'type': 'request_context', 'request_id': wireId, ...context});
    }
    pending.sent(wireId, id);
    _s.network.sendAudio(wireId, audio);
    _context = null;
  }

  void _remindIfSlow() {
    _stillWorking?.cancel();
    _stillWorking = Timer(_s.timing.stillWorkingAfter, () {
      if (_s.state == SessionState.processing &&
          _s.pendingId != null &&
          _s.clarification.prompt == null) {
        _s.announce(sessionStillWorkingMessage);
      }
    });
  }

  void applyTimeouts() {
    pending.requestTimeout = _s.timing.requestTimeout;
    pending.receiptTimeout = _s.timing.audioReceiptTimeout;
  }

  void acknowledge(int wireId) => pending.acknowledge(wireId);

  void onPartial(NluPartialResultEvent event) {
    if (event.requestId != _s.pendingId) return;
    _s.set(SessionState.processing, event.message);
    _s.speech.result(event.message);
  }

  void onError(ErrorEvent e) {
    if (e.requestId == null ||
        (!pending.contains(e.requestId!) && e.requestId != _s.pendingId)) {
      return;
    }
    clear(requestId: pending.root(e.requestId!));
    final message = _spokenError(e.code);
    if (_s.state == SessionState.listening) {
      _s.deferredNotice = message ?? e.message;
      return;
    }
    // Tiếng ồn kích hoạt liên tiếp: chỉ hiện chữ, không nhắc lại bằng giọng.
    if (message == speechUnclearMessage &&
        _s.listening.voiceTurn &&
        ++_s.listening.unclearVoiceTurns > 1) {
      _s.set(SessionState.ready, speechUnclearMessage);
      return;
    }
    if (message != null) {
      unawaited(_speakThenWait(message));
      return;
    }
    _s.set(SessionState.ready, e.message);
    _s.announce(e.message);
  }

  String? _spokenError(String? code) => switch (code) {
        'NLU_UNAVAILABLE' ||
        'NLU_PROCESSING_ERROR' ||
        'NLU_TIMEOUT' =>
          'Hina chưa xử lý được, bạn thử lại sau.',
        'NLU_INVALID_RESULT' => 'Hina chưa xử lý được, bạn nói lại nhé.',
        'NLU_CLARIFICATION_FAILED' =>
          'Hina chưa hiểu, bạn nói yêu cầu khác nhé.',
        'TARGET_CLARIFICATION_FAILED' => 'Chưa rõ đồ vật, bạn nói lại nhé.',
        'UNSUPPORTED_INTENT' => 'Hina chưa làm được việc này.',
        'INVALID_AUDIO' => 'Âm thanh lỗi, bạn nói lại nhé.',
        'ASR_UNAVAILABLE' ||
        'ASR_PROCESSING_ERROR' ||
        'ASR_TIMEOUT' =>
          'Chưa nghe được, bạn thử lại sau.',
        'ASR_EMPTY_RESULT' ||
        'ASR_LOW_CONFIDENCE' ||
        'ASR_INVALID_CONFIDENCE' =>
          speechUnclearMessage,
        _ => null,
      };

  Future<void> _speakThenWait(String message) async {
    final generation = _s.generation;
    final recovery = _recovery;
    bool current() =>
        _s.active &&
        !_s.paused &&
        !_s.disposed &&
        generation == _s.generation &&
        recovery == _recovery &&
        _s.state == SessionState.speaking &&
        _s.pendingId == null;
    _s.set(SessionState.speaking, message);
    // Đóng micro để bộ đệm trước kích hoạt không giữ giọng của Hina.
    await _s.voice?.stop();
    if (!current()) return;
    _s.speech.result(message);
    await _s.speech.whenIdle;
    // Bật lại nghe kể cả khi người dùng đã chạm để ngắt lời.
    if (!_s.disposed && !_s.paused) await _s.voice?.start();
    if (!current()) return;
    _s.set(SessionState.ready, message);
  }

  void _onRequestTimeout(int id) {
    if (!pending.contains(id)) return;
    _s.network.sendControl({'type': 'cancel', 'request_id': id});
    clear(requestId: id);
    if (_s.state == SessionState.listening) {
      _s.deferredNotice = requestSlowMessage;
      return;
    }
    _s.set(SessionState.ready, requestSlowMessage);
    _s.announce(requestSlowMessage);
  }

  void _onReceiptTimeout(int id) {
    if (!pending.contains(id)) return;
    if (!_s.network.isConnected) {
      _s.connection.onDisconnected();
      return;
    }
    _s.network.sendControl({'type': 'cancel', 'request_id': id});
    clear(requestId: id);
    if (_s.state == SessionState.listening) {
      _s.deferredNotice = requestNotSentMessage;
      return;
    }
    unawaited(_speakThenWait(requestNotSentMessage));
  }

  /// Bỏ một yêu cầu; không truyền mã thì bỏ yêu cầu đang chờ.
  void clear({int? requestId}) {
    final id = requestId ?? _s.pendingId;
    if (id != null) pending.remove(id);
    if (requestId != null && requestId != _s.pendingId) return;
    _recovery++;
    _s.pendingId = pending.latest;
    _audio = null;
    _s.clarification.close();
  }

  /// Mất kết nối: bỏ cả bản thu đang giữ lẫn câu trả lời đang chờ.
  void abandon() {
    clear();
    _context = null;
  }

  void dispose() {
    _stillWorking?.cancel();
    pending.clear();
  }
}
