// Khung binary WSS, khớp server/src/hina/transport/frame_protocol.py:
// [1 byte kind][4 byte request_id big-endian][payload]
import 'dart:typed_data';

const headerSize = 5;
const maxFrameBytes = 5 * 1024 * 1024;

enum Kind {
  audio(1), // mobile -> server: 1 lượt nói hoàn chỉnh
  image(2), // mobile -> server: 1 frame JPEG
  tts(3), // server -> mobile
  timedImage(4); // mobile -> server: thời gian thu nhận Unix ms rồi JPEG

  /// Gắn loại khung với mã truyền trên mạng.
  const Kind(this.code);
  final int code;

  /// Tra loại khung theo mã; trả null nếu không hỗ trợ.
  static Kind? fromCode(int code) {
    for (final k in Kind.values) {
      if (k.code == code) return k;
    }
    return null;
  }
}

class Frame {
  /// Lưu loại khung, mã yêu cầu và dữ liệu nhị phân.
  const Frame(this.kind, this.requestId, this.payload);
  final Kind kind;
  final int requestId;
  final Uint8List payload;
}

class ProtocolException implements Exception {
  /// Lưu lý do khung giao thức không hợp lệ.
  const ProtocolException(this.message);
  final String message;

  /// Trả mô tả lỗi giao thức để chẩn đoán.
  @override
  String toString() => 'Lỗi giao thức: $message';
}

/// Ghép tiêu đề và dữ liệu theo giao thức nhị phân.
Uint8List encodeFrame(Kind kind, int requestId, Uint8List payload) {
  final out = Uint8List(headerSize + payload.length);
  final view = ByteData.sublistView(out);
  view.setUint8(0, kind.code);
  view.setUint32(1, requestId, Endian.big);
  out.setRange(headerSize, out.length, payload);
  return out;
}

/// Kiểm tra kích thước, loại khung rồi tách dữ liệu.
Frame decodeFrame(Uint8List data) {
  if (data.length < headerSize || data.length > maxFrameBytes) {
    throw const ProtocolException('Kích thước khung không hợp lệ');
  }
  final view = ByteData.sublistView(data);
  final kind = Kind.fromCode(view.getUint8(0));
  if (kind == null) {
    throw ProtocolException('Loại khung không xác định: ${view.getUint8(0)}');
  }
  return Frame(kind, view.getUint32(1, Endian.big),
      Uint8List.sublistView(data, headerSize));
}
