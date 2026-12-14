from dataclasses import dataclass

from hina.modules.intent.model import Intent, NluResult


class RequestError(Exception):
    # Chỉ mang thông báo nghiệp vụ an toàn để gửi qua WebSocket.
    def __init__(self, code, message):
        self.code, self.message = code, message
        super().__init__(message)


# Kết quả trả cho người dùng; kết thúc phiên cần xác nhận riêng.
@dataclass(frozen=True)
class ResponsePart:
    text: str
    expires_at: float | None = None


@dataclass(frozen=True)
class Reply:
    intent: Intent | str
    text: str
    audio: bytes
    end_session: bool = False
    confirmation_required: bool = False
    nlu_result: NluResult | None = None
    partial: dict | None = None
    tts_fallback: bool = False
    expires_at: float | None = None
    parts: tuple[ResponsePart, ...] = ()
