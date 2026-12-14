import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hina_mobile/modules/camera/service.dart';
import 'package:hina_mobile/modules/network/connectivity.dart';
import 'package:hina_mobile/modules/network/manager.dart';
import 'package:hina_mobile/modules/permission/service.dart';
import 'package:hina_mobile/modules/request/clarification.dart';
import 'package:hina_mobile/modules/request/response.dart';
import 'package:hina_mobile/modules/request/service.dart';
import 'package:hina_mobile/modules/safety/alerts.dart';
import 'package:hina_mobile/modules/safety/question.dart';
import 'package:hina_mobile/modules/session/connection.dart';
import 'package:hina_mobile/modules/session/frames.dart';
import 'package:hina_mobile/modules/session/listening.dart';
import 'package:hina_mobile/modules/session/readiness.dart';
import 'package:hina_mobile/modules/session/state.dart';
import 'package:hina_mobile/modules/session/timing.dart';
import 'package:hina_mobile/modules/voice/activation.dart';
import 'package:hina_mobile/modules/voice/capture.dart';
import 'package:hina_mobile/modules/voice/playback.dart';
import 'package:hina_mobile/modules/voice/queue.dart';

/// Trạng thái dùng chung và lối đi giữa các thành phần của phiên.
class SessionContext {
  SessionContext({
    required this.network,
    required this.camera,
    required this.capture,
    required this.playback,
    required this.permissions,
    required this.voice,
    required this.connectivity,
    required this.timing,
    required this.askToEnableSafety,
    required this.clock,
    required this.onChanged,
  });

  final NetworkManager network;
  final CameraManager camera;
  final AudioCapture capture;
  final AudioPlayback playback;
  final Permissions permissions;
  final VoiceActivation? voice;
  final DeviceConnectivity? connectivity;
  final SessionTiming timing;
  final bool askToEnableSafety;
  final DateTime Function() clock;
  final VoidCallback onChanged;

  late final ReadinessCheck readiness = ReadinessCheck(this);
  late final Connection connection = Connection(this);
  late final Listening listening = Listening(this);
  late final FrameSender frames = FrameSender(this);
  late final RequestTurn turn = RequestTurn(this);
  late final ResponsePlayer responses = ResponsePlayer(this);
  late final Clarification clarification = Clarification(this);
  late final SafetyAlerts safety = SafetyAlerts(this);
  late final SafetyQuestion safetyQuestion = SafetyQuestion(this);

  late final SpeechQueue speech = SpeechQueue(playback,
      dangerRepeats: 1,
      repeatGap: timing.dangerRepeatGap,
      onFailure: responses.onSpeechFailure, onSpeaking: (speaking) {
    final mic = voice;
    if (mic is UtteranceActivation) mic.mute(speaking);
  });

  SessionState state = SessionState.init;
  String message = 'Đang khởi động';
  SupportSessionPhase phase = SupportSessionPhase.idle;
  bool active = false;
  bool activated = false;
  bool paused = false;
  bool disposed = false;
  bool cameraReady = false;

  /// Tăng khi phiên đóng hoặc mất kết nối; việc bất đồng bộ cũ dựa vào đây để bỏ.
  int generation = 0;
  int? pendingId; // yêu cầu đang chờ máy chủ trả lời
  int? listenId; // câu đang thu
  int? frameFor; // khung hình kế tiếp gửi đi mang mã câu này
  bool confirmationRequired = false;
  bool safetyEnabled = true;
  bool? safetyAvailable;
  String? deferredNotice; // chờ người dùng nói xong mới đọc
  void Function(bool)? onSafetyPreferenceChanged;

  /// Đổi trạng thái, báo cho giao diện và cho trang gỡ lỗi của máy chủ.
  void set(SessionState next, String text) {
    if (disposed) return;
    if (kDebugMode && next != state) {
      // Chỉ ghi lời báo lỗi/dừng; không ghi nội dung câu hỏi hoặc câu trả lời.
      final failure = {
        SessionState.error,
        SessionState.ended,
        SessionState.disconnected
      }.contains(next);
      debugPrint('Hina: ${next.name}${failure ? ' | $text' : ''}');
    }
    state = next;
    message = text;
    if (network.isConnected) {
      network.sendControl({
        'type': 'client_state',
        'state': next.name,
        'message': text,
        'request_id': pendingId ?? listenId ?? 0
      });
    }
    onChanged();
  }

  void announce(String text) => speech.announce(text);

  void fail(String text) {
    set(SessionState.error, text);
    announce(text);
  }

  /// Rung và bíp để người dùng biết micro đang thu hay đã gửi đi.
  void cue(Cue cue) {
    unawaited((cue == Cue.listening
            ? HapticFeedback.lightImpact()
            : HapticFeedback.mediumImpact())
        .catchError((Object _) {}));
    final speaker = playback;
    if (speaker is CuePlayback) {
      unawaited(
          (speaker as CuePlayback).playCue(cue).catchError((Object _) {}));
    }
  }

  /// Đọc câu trạng thái đã hoãn khi người dùng đang nói.
  void flushNotice() {
    final notice = deferredNotice;
    deferredNotice = null;
    if (notice != null) announce(notice);
  }
}
