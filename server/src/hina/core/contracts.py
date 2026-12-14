# Kiểu dữ liệu và hợp đồng gọi các dịch vụ AI.
from dataclasses import dataclass
from typing import Protocol

from hina.modules.chat.api import GeneralResult
from hina.modules.intent.model import NluResult
from hina.modules.objects.api import Detection
from hina.modules.reading.api import OcrResult
from hina.modules.scene.api import VisualResult
from hina.modules.speech.asr_api import AsrResult


class ASR(Protocol):
    # Chuyển một lượt âm thanh thành văn bản kèm độ tin cậy của API.
    async def transcribe(self, audio: bytes) -> AsrResult:
        pass


class NLU(Protocol):
    # Phân loại ý định và lấy vật được nhắc tới.
    async def parse(self, text: str, request_id: int) -> NluResult:
        pass


class GeneralQA(Protocol):
    # Trả lời câu hỏi ngoài ảnh bằng mô hình ngôn ngữ đã cấu hình.
    async def answer(self, question: str) -> GeneralResult:
        pass


class OCR(Protocol):
    # Đọc chữ trong vùng ảnh đã chọn.
    async def read(self, image: bytes) -> OcrResult:
        pass


class Detector(Protocol):
    # Trả nhãn, độ tin cậy và vùng ảnh chuẩn hóa của các đối tượng.
    async def detect(self, image: bytes) -> list[Detection]:
        pass


class TargetDetector(Protocol):
    # Tìm đối tượng theo tên và đặc điểm, tách khỏi nhận diện toàn ảnh.
    async def detect(self, image: bytes, target: str, query: str) -> list[Detection]:
        pass


class VLM(Protocol):
    # Mô tả ảnh hoặc trả lời câu hỏi dựa trên ảnh.
    async def analyze(
        self, image: bytes, query: str, target: str | None = None, *, mode: str = "qa"
    ) -> VisualResult:
        pass


class TTS(Protocol):
    # Tạo âm thanh cho câu trả lời đã tổng hợp.
    async def synthesize(self, text: str) -> bytes:
        pass


@dataclass(frozen=True)
class AiServices:
    asr: ASR
    nlu: NLU
    ocr: OCR
    safety_detector: Detector
    object_detector: Detector
    target_finder: TargetDetector
    general_qa: GeneralQA
    vlm: VLM
    tts: TTS
