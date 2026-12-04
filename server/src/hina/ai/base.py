# Kiểu dữ liệu và hợp đồng gọi các dịch vụ AI.

from dataclasses import dataclass
from enum import IntEnum
from typing import Protocol

from hina.geometry import Box


# Nhãn số của NLU API; gửi mobile dạng tên (xem gateway/ws.py).
class Intent(IntEnum):
    READ_TEXT = 1
    DESCRIBE_SCENE = 2
    ANSWER_VISUAL_QUESTION = 3
    END_SESSION = 4
    UNKNOWN = 5


@dataclass(frozen=True)
class Detection:
    label: str
    box: Box
    confidence: float


# Giữ ý định, vật cần tìm và lỗi có thể thử lại từ NLU.
@dataclass(frozen=True)
class NluResult:
    intent: Intent
    target_obj: str | None = None
    error: str | None = None
    details: dict | None = None


# Adapter gọi HTTP; inference chạy trong worker riêng để không chặn event loop.
class ASR(Protocol):
    # Chuyển một lượt âm thanh thành văn bản.
    async def transcribe(self, audio: bytes) -> str: ...


class NLU(Protocol):
    # Phân loại ý định và lấy vật được nhắc tới.
    async def parse(self, text: str) -> NluResult: ...


class OCR(Protocol):
    # Đọc chữ trong vùng ảnh đã chọn.
    async def read(self, image: bytes) -> str: ...


class Detector(Protocol):
    # Trả nhãn, độ tin cậy và vùng ảnh chuẩn hóa của các đối tượng.
    async def detect(self, image: bytes) -> list[Detection]: ...


class VLM(Protocol):
    # Mô tả ảnh hoặc trả lời câu hỏi dựa trên ảnh.
    async def answer(self, image: bytes, question: str | None) -> str: ...


class TTS(Protocol):
    # Tạo âm thanh cho câu trả lời đã tổng hợp.
    async def synthesize(self, text: str) -> bytes: ...


@dataclass(frozen=True)
class AiServices:
    asr: ASR
    nlu: NLU
    ocr: OCR
    detector: Detector
    vlm: VLM
    tts: TTS
    text_detector: Detector  # vùng chữ cho READ_TEXT; `detector` là vật cản cho Safety
    target_detector: Detector
