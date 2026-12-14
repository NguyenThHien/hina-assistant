import 'dart:typed_data';

/// Sự kiện từ server (JSON text frame) cộng với trạng thái kết nối.
sealed class ServerEvent {
  /// Khởi tạo sự kiện thuộc giao thức máy chủ.
  const ServerEvent();

  /// null nếu `type` không biết hoặc thiếu/sai kiểu trường.
  static ServerEvent? fromJson(Map<String, dynamic> j) {
    if ({'pong', 'SESSION_ACTIVE', 'SESSION_STATUS'}.contains(j['type']) &&
        j['state'] is String) {
      return SessionStatusEvent(
          state: j['state'] as String,
          safetyAvailable: j['safety_available'] == true,
          safetyEnabled: j['safety_enabled'] == true,
          connectionId: j['connection_id'] as String?,
          frameDelayMs: (j['frame_delay_ms'] as num?)?.toDouble());
    }
    switch (j) {
      case {'type': 'SAFETY_CHOICE_RESULT'}:
        return RequestEvent('SAFETY_CHOICE_RESULT', j);
      case {
            'type': 'alert',
            'alert_id': String id,
            'track_id': String track,
            'risk_level': String risk,
            'hazard_type': String label,
            'position': String position,
            'alert_text': String text,
            'expires_at': num expiry
          }
          when {'HIGH', 'MEDIUM'}.contains(risk) && expiry.isFinite:
        return AlertEvent(
            level: risk == 'HIGH' ? 'danger' : 'warning',
            label: label,
            direction: position,
            eventId: id,
            trackId: track,
            expiresAt: expiry.toDouble(),
            alertText: text);
      case {'type': String type}
          when {
            'REQUEST_STATE',
            'RESPONSE_STATUS_REQUEST',
            'RESPONSE_SYNC',
            'cancelled'
          }.contains(type):
        return RequestEvent(type, j);
      case {'type': String code, 'message': String message}
          when code.startsWith('SAFETY_'):
        return SafetyStatusEvent(code == 'SAFETY_RESTORED', message,
            code: code);
      case {
          'type': 'TTS_FALLBACK',
          'request_id': int id,
          'text': String text,
          'message': String message
        }:
        return TtsFallbackEvent(id, text, message);
      case {
            'type': String code,
            'request_id': int requestId,
            'message': String message,
          }
          when code == 'INTENT_CLARIFICATION_REQUIRED' ||
              code == 'TARGET_CONFIRMATION_REQUIRED' ||
              code == 'TARGET_CLARIFICATION_REQUIRED':
        if ((j['target_obj'] != null && j['target_obj'] is! String) ||
            (j['prompt_id'] != null && j['prompt_id'] is! int)) {
          return null;
        }
        return NluPromptEvent(
            requestId: requestId,
            code: code,
            message: message,
            confirmationId: j['confirmation_id'] is String
                ? j['confirmation_id'] as String
                : null,
            targetObj: j['target_obj'] as String?,
            promptId: j['prompt_id'] as int?);
      case {
          'type': 'NLU_PARTIAL_RESULT',
          'request_id': int requestId,
          'message': String message
        }:
        return NluPartialResultEvent(requestId: requestId, message: message);
      case {'type': 'AUDIO_RECEIVED', 'request_id': int requestId}:
        return AudioReceivedEvent(requestId);
      case {
          'type': 'result',
          'request_id': int requestId,
          'intent': String intent,
          'text': String text,
        }:
        return ResultEvent(
            requestId: requestId,
            intent: intent,
            text: text,
            sessionId:
                j['session_id'] is String ? j['session_id'] as String : null,
            requestSeq:
                j['request_seq'] is int ? j['request_seq'] as int : null,
            expiresAt: j['expires_at'] is num
                ? (j['expires_at'] as num).toDouble()
                : null,
            parts: j['parts'] is List
                ? (j['parts'] as List)
                    .whereType<Map>()
                    .map((item) => Map<String, dynamic>.from(item))
                    .toList()
                : const [],
            confirmationRequired: j['confirmation_required'] == true);
      case {'type': 'error', 'message': String message}:
        final id = j['request_id'];
        return ErrorEvent(
            requestId: id is int ? id : null,
            code: j['code'] is String ? j['code'] as String : null,
            message: message);
      case {'type': 'session_ended'}:
        return const SessionEndedEvent();
      case {'type': 'alert_clear'}:
        return AlertClearEvent(
            j['event_id'] is String ? j['event_id'] as String : null,
            trackId: j['track_id'] is String ? j['track_id'] as String : null);
      default:
        return null;
    }
  }
}

class SessionStatusEvent extends ServerEvent {
  const SessionStatusEvent(
      {required this.state,
      required this.safetyAvailable,
      required this.safetyEnabled,
      this.connectionId,
      this.frameDelayMs});
  final String state;
  final bool safetyAvailable;
  final bool safetyEnabled;
  final String? connectionId;
  final double? frameDelayMs;
}

class ReconnectingEvent extends ServerEvent {
  const ReconnectingEvent(this.message);
  final String message;
}

class ConnectionFailedEvent extends ServerEvent {
  const ConnectionFailedEvent(this.message, {this.expired = false});
  final String message;
  final bool expired;
}

class TtsFallbackEvent extends ServerEvent {
  /// Giữ văn bản gốc khi âm thanh máy chủ không dùng được.
  const TtsFallbackEvent(this.requestId, this.text, this.message);
  final int requestId;
  final String text;
  final String message;
}

class NluPromptEvent extends ServerEvent {
  /// Lưu câu hỏi và mã lượt làm rõ để phản hồi đúng yêu cầu.
  const NluPromptEvent(
      {required this.requestId,
      required this.code,
      required this.message,
      this.targetObj,
      this.confirmationId,
      this.promptId});
  final int requestId;
  final String code;
  final String message;
  final String? targetObj;
  final String? confirmationId;
  final int? promptId;
}

class NluPartialResultEvent extends ServerEvent {
  /// Thông báo phần có thể xử lý trong khi vẫn chờ kết quả cuối.
  const NluPartialResultEvent({required this.requestId, required this.message});
  final int requestId;
  final String message;
}

class ConnectedEvent extends ServerEvent {
  /// Báo kết nối phiên đã sẵn sàng.
  const ConnectedEvent();
}

class DisconnectedEvent extends ServerEvent {
  /// Báo kết nối phiên đã bị ngắt.
  const DisconnectedEvent();
}

class AudioReceivedEvent extends ServerEvent {
  const AudioReceivedEvent(this.requestId);
  final int requestId;
}

class SessionEndedEvent extends ServerEvent {
  /// Máy chủ xác nhận phiên đã kết thúc.
  const SessionEndedEvent();
}

class AlertClearEvent extends ServerEvent {
  /// Xóa cảnh báo theo mã; thiếu mã thì xóa mọi cảnh báo cũ.
  const AlertClearEvent(this.eventId, {this.trackId});
  final String? eventId;
  final String? trackId;
}

class SafetyStatusEvent extends ServerEvent {
  /// Báo thay đổi khả năng hoạt động của bộ cảnh báo an toàn.
  const SafetyStatusEvent(this.available, this.message, {this.code});
  final bool available;
  final String message;
  final String? code;
}

class ResultEvent extends ServerEvent {
  /// Lưu trả lời, âm thanh và yêu cầu xác nhận.
  const ResultEvent(
      {required this.requestId,
      required this.intent,
      required this.text,
      this.audio,
      this.sessionId,
      this.requestSeq,
      this.expiresAt,
      this.parts = const [],
      this.confirmationRequired = false});
  final bool confirmationRequired;
  final int requestId;
  final String intent;
  final String text;
  final String? sessionId;
  final int? requestSeq;
  final double? expiresAt;
  final List<Map<String, dynamic>> parts;

  /// Giữ phần độc lập như văn bản OCR khi vị trí hoặc cảnh cũ đã hết hạn.
  String currentText(double now) {
    if (expiresAt == null || now < expiresAt!) return text;
    final current = parts.where((part) =>
        part['expires_at'] == null ||
        (part['expires_at'] is num && (part['expires_at'] as num) > now));
    return [
      ...current.map((part) => part['text']).whereType<String>(),
      'Thông tin hình ảnh trước đó không còn cập nhật. Bạn vui lòng đưa ra yêu cầu lại.'
    ].join('\n');
  }

  /// Âm thanh TTS gửi trước kết quả; null thì máy tự đọc [text].
  final Uint8List? audio;

  /// Giữ nội dung kết quả và thay âm thanh đính kèm.
  ResultEvent withAudio(Uint8List? audio) => _copy(text: text, audio: audio);

  /// Lời thay thế khi giọng máy chủ lỗi; âm thanh cũ không còn khớp.
  ResultEvent withText(String text) => _copy(text: text);

  ResultEvent _copy({required String text, Uint8List? audio}) => ResultEvent(
      requestId: requestId,
      intent: intent,
      text: text,
      audio: audio,
      sessionId: sessionId,
      requestSeq: requestSeq,
      expiresAt: expiresAt,
      parts: parts,
      confirmationRequired: confirmationRequired);
}

class PolicyEvent extends ServerEvent {
  /// Chỉ truyền các ngưỡng công khai của phiên đến bộ điều phối.
  const PolicyEvent(this.values);
  final Map<String, dynamic> values;
}

class RequestEvent extends ServerEvent {
  /// Giữ sự kiện hàng đợi; các trường được kiểm tra trước khi thay đổi trạng thái.
  const RequestEvent(this.type, this.data);
  final String type;
  final Map<String, dynamic> data;
}

class ErrorEvent extends ServerEvent {
  /// Lưu lỗi máy chủ và mã yêu cầu liên quan.
  const ErrorEvent({this.requestId, this.code, required this.message});
  final int? requestId;
  final String? code;
  final String message;
}

class AlertEvent extends ServerEvent {
  /// Lưu nguy hiểm, vật cản và hướng để đọc cảnh báo.
  const AlertEvent({
    required this.level,
    required this.label,
    required this.direction,
    this.eventId,
    this.trackId,
    this.expiresAt,
    required this.alertText,
  });
  final String level; // 'danger' | 'warning'
  final String? eventId;
  final String? trackId;
  final double? expiresAt;
  final String alertText;
  final String label;
  final String direction; // 'left' | 'ahead' | 'right'

  String get speech => alertText;
}
