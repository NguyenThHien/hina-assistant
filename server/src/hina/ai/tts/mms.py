import httpx

from hina.ai.http_api import post_model

MAX_TEXT_CHARS = 1000  # API trả 422 nếu dài hơn


# TTS qua mms-tts-vie-api; trả WAV 16 kHz (mobile nhận diện qua header RIFF).
class MmsTTS:
    # Thiết lập endpoint MMS-TTS và khóa API.
    def __init__(self, http: httpx.AsyncClient, base_url: str, api_key: str) -> None:
        self._http, self._key = http, api_key
        self._url = f"{base_url.rstrip('/')}/tts"

    # Tạo giọng nói và từ chối văn bản vượt giới hạn.
    async def synthesize(self, text: str) -> bytes:
        if len(text) > MAX_TEXT_CHARS:
            raise ValueError("Văn bản vượt giới hạn MMS; chuyển sang giọng đọc trên điện thoại.")
        # Không tự timeout: Orchestrator bọc bằng asyncio.timeout(tts_timeout_s).
        res = await post_model(self._http, self._url, self._key, timeout=None, json={"text": text})
        return res.content
