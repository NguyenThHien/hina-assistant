import 'dart:async';

import 'package:flutter/services.dart';
import 'package:hina_mobile/modules/network/events.dart';
import 'package:hina_mobile/modules/session/context.dart';
import 'package:hina_mobile/modules/session/state.dart';
import 'package:hina_mobile/modules/voice/playback.dart';

/// Nhận kết quả theo đúng thứ tự, đọc lên và báo lại cho máy chủ.
class ResponsePlayer {
  ResponsePlayer(this._s);

  final SessionContext _s;
  final _states = <int, String>{};
  final _received = <int>{};
  final _fallbacks = <int, TtsFallbackEvent>{};
  int _lastSeq = 0;
  ResultEvent? _outOfOrder;
  ResultEvent? _current;
  int _revision = 0;
  int? _latestId;
  Completer<String?>? _fallbackReply;
  bool speechFailed = false;

  void reset() {
    _s.turn.pending.clear();
    _states.clear();
    _received.clear();
    _fallbacks.clear();
    _lastSeq = 0;
    _current = null;
  }

  void forgetSync() => _outOfOrder = null;

  /// Người dùng nói chen: nội dung đang đọc coi như đã hủy.
  void interrupt() {
    cancelFallback();
    speechFailed = false;
    if (_current case final result?) {
      if (_states[result.requestId] == 'PLAYING') {
        _states[result.requestId] = 'CANCELLED';
      }
    }
  }

  void onResult(ResultEvent r, {bool sequenceConfirmed = false}) {
    if (!_isExpected(r)) return;
    final seq = r.requestSeq;
    if (seq != null) {
      if (seq <= _lastSeq) return;
      if (!sequenceConfirmed && seq != _lastSeq + 1) {
        _outOfOrder = r;
        _s.network.sendControl({'type': 'RESPONSE_SYNC_REQUEST'});
        return;
      }
      _lastSeq = seq;
    }
    if (r.requestId > 0) _received.add(r.requestId);
    if (_received.length > 128) _received.remove(_received.first);
    final fallback = _fallbacks.remove(r.requestId);
    _s.turn.clear(requestId: r.requestId);
    _latestId = r.requestId;
    speechFailed = false;
    _s.listening.unclearVoiceTurns = 0;
    if (r.intent == 'END_SESSION' && !r.confirmationRequired) {
      unawaited(_s.connection.stop(r.text));
      return;
    }
    _s.confirmationRequired = r.confirmationRequired;
    final result = fallback == null ? r : r.withText(fallback.text);
    _current = result;
    if (_s.state != SessionState.listening) {
      _s.set(SessionState.speaking, result.text);
    }
    unawaited(_play(result));
  }

  bool _isExpected(ResultEvent r) {
    if (r.sessionId != null && r.sessionId != _s.network.sessionId) {
      return false;
    }
    if (r.requestId > 0 && _received.contains(r.requestId)) return false;
    final aboutSession = r.requestId == 0 &&
        (r.intent == 'END_SESSION' || r.intent == 'CONTINUE_SESSION');
    return _s.turn.pending.contains(r.requestId) ||
        r.requestId == _s.pendingId ||
        aboutSession;
  }

  Future<void> _play(ResultEvent result) async {
    final revision = ++_revision;
    final generation = _s.generation;
    bool stale() =>
        !_s.active ||
        generation != _s.generation ||
        revision != _revision ||
        _states[result.requestId] != 'PLAYING';
    _states[result.requestId] = 'PLAYING';
    await _s.speech.whenIdle;
    if (stale() || _s.paused) return;
    speechFailed = false;
    _speak(result);
    await _s.speech.whenIdle;
    if (stale() || _s.disposed) return;
    final state = speechFailed ? 'FAILED' : 'COMPLETED';
    _states[result.requestId] = state;
    if (result.requestId > 0) {
      _s.network.sendControl({
        'type': state == 'COMPLETED' ? 'RESPONSE_COMPLETED' : 'RESPONSE_FAILED',
        'request_id': result.requestId
      });
    }
    if (identical(_current, result)) _current = null;
    if (_s.state == SessionState.speaking) {
      _s.set(SessionState.ready, _s.message);
    }
    _s.safetyQuestion.offerIfIdle();
  }

  void _speak(ResultEvent result) {
    double now() => _s.clock().millisecondsSinceEpoch / 1000;
    final text = result.currentText(now());
    _s.speech.result(text,
        audio: text == result.text ? result.audio : null,
        isValid: () {
          if (_states[result.requestId] != 'PLAYING') return false;
          if (result.expiresAt == null || now() < result.expiresAt!) {
            return true;
          }
          _s.speech.result(result.currentText(now()));
          return false;
        },
        recover: () => _recoverAudio(result.requestId, result.text));
  }

  /// Máy không giải mã được giọng máy chủ: xin lại lời để tự đọc.
  Future<String?> _recoverAudio(int id, String original) async {
    if (!_s.active || _s.paused || _s.disposed || _latestId != id) return null;
    final reply = Completer<String?>();
    _fallbackReply = reply;
    _s.network.sendControl({'type': 'AUDIO_DECODE_ERROR', 'request_id': id});
    try {
      return await reply.future
          .timeout(_s.timing.ttsFallbackTimeout, onTimeout: () => original);
    } finally {
      if (identical(_fallbackReply, reply)) _fallbackReply = null;
    }
  }

  void onFallback(TtsFallbackEvent e) {
    if (_s.turn.pending.contains(e.requestId)) {
      _fallbacks[e.requestId] = e;
    } else if (e.requestId == _latestId) {
      final reply = _fallbackReply;
      if (reply != null && !reply.isCompleted) reply.complete(e.text);
    }
  }

  void cancelFallback() {
    _latestId = null;
    final reply = _fallbackReply;
    _fallbackReply = null;
    if (reply != null && !reply.isCompleted) reply.complete(null);
  }

  void onRequestEvent(RequestEvent event) {
    final data = event.data;
    final id = data['request_id'];
    switch (event.type) {
      case 'RESPONSE_STATUS_REQUEST':
        if (id is int) {
          _s.network.sendControl({
            'type': 'RESPONSE_STATUS',
            'request_id': id,
            'state': _states[id] ?? 'UNKNOWN'
          });
        }
      case 'RESPONSE_SYNC':
        final result = _outOfOrder;
        if (result != null &&
            data['expected_request_id'] == result.requestId &&
            data['expected_request_seq'] == result.requestSeq) {
          _outOfOrder = null;
          onResult(result, sequenceConfirmed: true);
        }
      case 'cancelled':
        if (id is int) {
          _s.turn.pending.remove(id);
          _states[id] = 'CANCELLED';
        }
    }
  }

  Future<void> onSpeechFailure(
      String text, bool output, bool Function() isCurrent) async {
    if (_s.disposed || _s.paused || !isCurrent()) return;
    final generation = _s.generation;
    speechFailed = true;
    _s.safety.reportPlaybackError();
    const speakerBroken =
        'Không thể phát âm thanh. Vui lòng kiểm tra loa hoặc tai nghe.';
    final error = output
        ? speakerBroken
        : 'Hina không thể phát nội dung phản hồi bằng giọng nói.';
    _s.set(_s.state, '$text\n$error');
    try {
      await HapticFeedback.vibrate();
    } catch (_) {}
    bool stale() =>
        generation != _s.generation || _s.paused || _s.disposed || !isCurrent();
    if (output || stale()) return;
    final audio = _s.playback;
    if (audio is! SpeechFailurePlayback) return;
    try {
      await (audio as SpeechFailurePlayback).playSpeechFailure();
    } catch (_) {
      if (!isCurrent()) return;
      try {
        await _s.playback.stop();
      } catch (_) {}
      if (!stale()) _s.set(_s.state, '$text\n$speakerBroken');
    }
  }
}
