import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hina_mobile/modules/session/context.dart';
import 'package:hina_mobile/modules/session/messages.dart';
import 'package:hina_mobile/modules/session/state.dart';
import 'package:hina_mobile/modules/voice/playback.dart';

/// Một lượt nói: mở micro, thu, rồi giao bản thu cho `RequestTurn`.
class Listening {
  Listening(this._s);

  final SessionContext _s;
  int _nextRequestId = 1;
  bool _starting = false;
  bool _finishing = false;
  bool voiceTurn = false;
  int unclearVoiceTurns = 0;
  int silentTurns = 0; // số lần liền mở micro mà không nghe thấy gì
  Timer? _timeLimit;

  void onWake() {
    if ((_s.state == SessionState.ready || _s.state == SessionState.ended) &&
        !_s.paused &&
        !_s.speech.isSpeaking) {
      unawaited(start(fromVoice: true));
    }
  }

  Future<void> start({bool fromVoice = false}) async {
    if (_starting || _s.paused || _s.disposed || _s.connection.stopping) return;
    if (_s.state == SessionState.processing) return; // mỗi lúc một yêu cầu
    if (_s.phase == SupportSessionPhase.reconnecting ||
        _s.phase == SupportSessionPhase.ending) {
      return;
    }
    if (_s.safetyQuestion.asking) _s.clarification.deadline?.cancel();
    final answering = _s.clarification.awaitingId;
    if (_s.clarification.prompt != null && answering == null) return;
    if (answering != null) {
      if (_s.speech.isSpeaking || !_s.network.isConnected) return;
      _s.clarification.stopWaiting();
    }
    if (!await _openMicrophone(fromVoice, answering)) return;
    if (answering != null && _s.pendingId != answering) {
      await _s.capture.stop();
      return;
    }
    _s.listenId = _s.frameFor = _nextRequestId++;
    // Câu ngắn: TalkBack đọc câu này đúng lúc micro đang thu.
    _s.set(SessionState.listening, sessionListeningMessage);
    _s.cue(Cue.listening);
    _timeLimit = Timer(_s.timing.maxListen, () => unawaited(finish()));
    // Ảnh của câu hỏi chụp ngay lúc kích hoạt; nếu đang chụp dở thì khung đó mang mã.
    if (!_s.active) {
      _s.connection.opening = _s.connection.open();
    } else {
      await _s.frames.send();
    }
  }

  Future<bool> _openMicrophone(bool fromVoice, int? answering) async {
    _starting = true;
    voiceTurn = fromVoice;
    if (!fromVoice) unclearVoiceTurns = 0; // bấm nút là chủ ý, không phải ồn
    final generation = _s.generation;
    try {
      _s.responses.interrupt();
      _s.turn.describeNext();
      await _s.speech.clear();
      await _s.capture.start(fromVoice: fromVoice);
      if (_s.disposed || _s.paused || generation != _s.generation) {
        await _s.capture.stop();
        return false;
      }
      return true;
    } on Exception {
      if (answering != null) {
        _s.clarification.cancel('Không thu được âm thanh. Hãy thử lại.');
      } else {
        _s.fail('Không thu được âm thanh.');
      }
      return false;
    } finally {
      _starting = false;
    }
  }

  Future<void> finish({bool endedBySilence = false}) async {
    if (_s.state != SessionState.listening || _finishing) return;
    _finishing = true;
    cancelTimeLimit();
    final generation = _s.generation;
    Uint8List audio;
    try {
      audio = await _s.capture.stop();
    } on Exception {
      _onRecordingFailed(generation);
      return;
    } finally {
      _finishing = false;
    }
    final opening = _s.connection.opening;
    await opening;
    _s.connection.opening = null;
    if (_s.state != SessionState.listening ||
        !_s.active ||
        (opening == null && generation != _s.generation)) {
      return;
    }
    final id = _s.listenId;
    _s.listenId = null;
    _s.flushNotice();
    if (endedBySilence && !_s.capture.heardSpeech && _s.turn.isNewRequest) {
      _s.frameFor = null;
      await _askForRequest();
      return;
    }
    if (audio.isEmpty || id == null) {
      _onNothingRecorded();
      return;
    }
    await _s.turn.send(id, audio);
  }

  void _onRecordingFailed(int generation) {
    if (!_s.active || generation != _s.generation) return;
    const text = 'Không thu được âm thanh. Hãy thử lại.';
    if (_s.clarification.prompt != null) {
      _s.clarification.cancel(text);
      return;
    }
    _s.listenId = _s.frameFor = null;
    _s.set(SessionState.ready, text);
    _s.announce(text);
    _s.flushNotice();
  }

  void _onNothingRecorded() {
    const text = 'Chưa thu được âm thanh. Bạn nói lại nhé.';
    if (_s.clarification.prompt != null) {
      _s.clarification.cancel(text);
      return;
    }
    _s.set(SessionState.ready, text);
    _s.announce(text);
  }

  /// Mở micro mà không ai nói: nhắc một lần rồi nghe lại, sau đó đứng chờ.
  Future<void> _askForRequest() async {
    final retry = ++silentTurns == 1;
    final text = retry ? sessionAskRequestMessage : sessionStandByMessage;
    final generation = _s.generation;
    _s.set(retry ? SessionState.speaking : SessionState.ready, text);
    _s.announce(text);
    if (!retry) return;
    await _s.speech.whenIdle;
    if (generation == _s.generation &&
        _s.state == SessionState.speaking &&
        !_s.paused &&
        !_s.disposed) {
      await start();
    }
  }

  void cancelTimeLimit() => _timeLimit?.cancel();

  void dispose() => _timeLimit?.cancel();
}
