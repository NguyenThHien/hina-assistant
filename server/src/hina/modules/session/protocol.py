# Khung nhị phân WSS: [1 byte kind][4 byte request_id big-endian][payload].

import struct
from enum import IntEnum

_HEADER = struct.Struct(">BI")
MAX_FRAME_BYTES = 5 * 1024 * 1024


class Kind(IntEnum):
    AUDIO = 1  # client -> server: 1 lượt nói hoàn chỉnh (VAD cắt ở mobile)
    TTS = 3  # server -> client: audio phản hồi
    TIMED_IMAGE = 4  # client -> server: 8 byte thời gian chụp (Unix ms) rồi JPEG


class ProtocolError(ValueError):
    pass


# Đọc loại, mã yêu cầu và nội dung từ khung nhị phân.
def decode_frame(data: bytes, *, max_bytes: int = MAX_FRAME_BYTES) -> tuple[Kind, int, bytes]:
    if not _HEADER.size <= len(data) <= max_bytes:
        raise ProtocolError("Kích thước khung dữ liệu không hợp lệ.")
    kind, request_id = _HEADER.unpack_from(data)
    try:
        return Kind(kind), request_id, data[_HEADER.size :]
    except ValueError:
        raise ProtocolError(f"Loại khung dữ liệu không hợp lệ: {kind}.") from None


# Đóng gói nội dung thành khung nhị phân.
def encode_frame(kind: Kind, request_id: int, payload: bytes) -> bytes:
    return _HEADER.pack(kind, request_id) + payload
