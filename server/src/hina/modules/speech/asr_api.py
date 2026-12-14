from dataclasses import dataclass

import httpx

ASR_UNAVAILABLE_MESSAGE = "Hina tạm thời không thể nhận dạng giọng nói. Bạn vui lòng thử lại sau."

ASR_RESULT_MESSAGE = "Hina chưa nghe rõ yêu cầu của bạn. Bạn vui lòng nói lại."


class AsrError(Exception):
    # Chỉ giữ mã lỗi và lời nhắc an toàn, không đưa chi tiết API tới app.
    def __init__(self, code: str) -> None:
        self.code = code
        self.message = (
            ASR_RESULT_MESSAGE
            if code in {"ASR_EMPTY_RESULT", "ASR_LOW_CONFIDENCE", "ASR_INVALID_CONFIDENCE"}
            else ASR_UNAVAILABLE_MESSAGE
        )
        super().__init__(self.message)


# Văn bản và độ tin cậy trực tiếp từ API nhận dạng giọng nói.
@dataclass(frozen=True)
class AsrResult:
    text: str
    confidence: float | None


class AsrApi:
    # Nhận khóa bí mật từ cấu hình .env của server.
    def __init__(self, http: httpx.AsyncClient, api_key: str, timeout_s: float = 5) -> None:
        self._http = http
        self._key = api_key
        self._timeout = timeout_s

    # Gửi WAV tiếng Việt và phân loại lỗi kết nối, quá hạn hoặc lỗi xử lý.
    async def transcribe(self, audio: bytes) -> AsrResult:
        try:
            response = await self._http.post(
                "https://api.deepgram.com/v1/listen",
                headers={"Authorization": f"Token {self._key}", "Content-Type": "audio/wav"},
                params={"model": "nova-3", "language": "vi", "smart_format": "true"},
                content=audio,
                timeout=self._timeout,
            )
        except httpx.TimeoutException:
            raise AsrError("ASR_TIMEOUT") from None
        except httpx.RequestError:
            raise AsrError("ASR_UNAVAILABLE") from None
        if response.status_code in {401, 403, 429} or response.status_code >= 500:
            raise AsrError("ASR_UNAVAILABLE")
        if response.status_code != 200:
            raise AsrError("ASR_PROCESSING_ERROR")
        return self._decode_result(response)

    # Lấy nguyên văn bản và confidence do API trả, không tự ước lượng điểm.
    def _decode_result(self, response: httpx.Response) -> AsrResult:
        try:
            alternative = response.json()["results"]["channels"][0]["alternatives"][0]
            text = alternative["transcript"]
            if not isinstance(text, str):
                raise ValueError
            return AsrResult(text, alternative.get("confidence"))
        except (ValueError, KeyError, IndexError, TypeError, AttributeError):
            raise AsrError("ASR_PROCESSING_ERROR") from None
