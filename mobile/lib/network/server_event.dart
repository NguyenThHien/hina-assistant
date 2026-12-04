import 'dart:typed_data';

/// Sự kiện từ server (JSON text frame) cộng với trạng thái kết nối.
sealed class ServerEvent {
  /// Khởi tạo sự kiện thuộc giao thức máy chủ.
  const ServerEvent();

  /// null nếu `type` không biết hoặc thiếu/sai kiểu trường.
  static ServerEvent? fromJson(Map<String, dynamic> j) {
    switch (j) {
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
            confirmationRequired: j['confirmation_required'] == true,
            warning: j['warning'] is String ? j['warning'] as String : null);
      case {
          'type': 'alert',
          'level': String level,
          'label': String label,
          'direction': String direction,
        }:
        final d = j['distance_m'];
        return AlertEvent(
          level: level,
          label: label,
          direction: direction,
          distanceM: d is num ? d.toDouble() : null,
          eventId: j['event_id'] is String ? j['event_id'] as String : null,
        );
      case {'type': 'error', 'message': String message}:
        final id = j['request_id'];
        return ErrorEvent(requestId: id is int ? id : null, message: message);
      case {'type': 'pong'}:
        return const PongEvent();
      case {'type': 'session_ended'}:
        return const SessionEndedEvent();
      case {'type': 'alert_clear'}:
        return AlertClearEvent(
            j['event_id'] is String ? j['event_id'] as String : null);
      case {
          'type': 'safety_status',
          'available': bool available,
          'message': String message
        }:
        return SafetyStatusEvent(available, message);
      default:
        return null;
    }
  }
}

class ConnectedEvent extends ServerEvent {
  /// Báo kết nối phiên đã sẵn sàng.
  const ConnectedEvent();
}

class DisconnectedEvent extends ServerEvent {
  /// Báo kết nối phiên đã bị ngắt.
  const DisconnectedEvent();
}

class PongEvent extends ServerEvent {
  /// Xác nhận phản hồi nhịp kiểm tra của máy chủ.
  const PongEvent();
}

class SessionEndedEvent extends ServerEvent {
  /// Máy chủ xác nhận phiên đã kết thúc.
  const SessionEndedEvent();
}

class AlertClearEvent extends ServerEvent {
  /// Xóa cảnh báo theo mã; thiếu mã thì xóa mọi cảnh báo cũ.
  const AlertClearEvent(this.eventId);
  final String? eventId;
}

class SafetyStatusEvent extends ServerEvent {
  /// Báo thay đổi khả năng hoạt động của bộ cảnh báo an toàn.
  const SafetyStatusEvent(this.available, this.message);
  final bool available;
  final String message;
}

class ResultEvent extends ServerEvent {
  /// Lưu trả lời, âm thanh và yêu cầu xác nhận.
  const ResultEvent(
      {required this.requestId,
      required this.intent,
      required this.text,
      this.audio,
      this.confirmationRequired = false,
      this.warning});
  final bool confirmationRequired;
  final String? warning;
  final int requestId;
  final String intent;
  final String text;

  /// Âm thanh TTS gửi trước kết quả; null thì máy tự đọc [text].
  final Uint8List? audio;

  /// Giữ nội dung kết quả và thay âm thanh đính kèm.
  ResultEvent withAudio(Uint8List? audio) => ResultEvent(
      requestId: requestId,
      intent: intent,
      text: text,
      audio: audio,
      confirmationRequired: confirmationRequired,
      warning: warning);
}

class ErrorEvent extends ServerEvent {
  /// Lưu lỗi máy chủ và mã yêu cầu liên quan.
  const ErrorEvent({this.requestId, required this.message});
  final int? requestId;
  final String message;
}

const _labelsVi = {
  'person': 'người',
  'motorcycle': 'xe máy',
  'car': 'ô tô',
  'bus': 'xe buýt',
  'truck': 'xe tải',
  'train': 'tàu hỏa',
  'chair': 'ghế',
  'bench': 'ghế dài',
  'couch': 'ghế sofa',
  'dining table': 'bàn ăn',
  'potted plant': 'chậu cây',
  'suitcase': 'va li',
  'fire hydrant': 'trụ nước chữa cháy',
  'bicycle': 'xe đạp',
  'pole': 'cột',
  'pothole': 'ổ gà',
  'stairs': 'cầu thang',
  'bin': 'thùng rác',
  'fence': 'hàng rào',
};
const _directionsVi = {
  'left': 'bên trái',
  'ahead': 'phía trước',
  'right': 'bên phải'
};

class AlertEvent extends ServerEvent {
  /// Lưu nguy hiểm, vật cản và hướng để đọc cảnh báo.
  const AlertEvent({
    required this.level,
    required this.label,
    required this.direction,
    this.distanceM,
    this.eventId,
  });
  final String level; // 'danger' | 'warning'
  final String? eventId;
  final String label;
  final String direction; // 'left' | 'ahead' | 'right'
  final double? distanceM; // null nếu server không đủ tin cậy

  /// Câu đọc cục bộ bằng TTS của điện thoại.
  String get speech {
    final what = _labelsVi[label] ?? label;
    final where = _directionsVi[direction] ?? direction;
    final d = distanceM;
    final dist = d == null ? '' : ', cách khoảng ${d.toStringAsFixed(1)} mét';
    return '${level == 'danger' ? 'Nguy hiểm! ' : 'Cẩn thận, '}$what $where$dist';
  }
}
