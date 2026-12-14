import asyncio
import json
from dataclasses import asdict

from starlette.websockets import WebSocketDisconnect

from hina.modules.intent.model import Intent
from hina.modules.request.model import Reply
from hina.modules.session.protocol import Kind, encode_frame


# Văn bản thay thế luôn giữ nguyên mã yêu cầu và nội dung cần đọc.
def tts_fallback(rid: int, text: str) -> dict:
    return {
        "type": "TTS_FALLBACK",
        "request_id": rid,
        "text": text,
        "message": "Hina sẽ đọc nội dung bằng giọng nói trên thiết bị.",
    }


class Outbox:
    # Mỗi socket có một khóa gửi để audio và kết quả không bị cảnh báo chen giữa.
    def __init__(self, ws, on_json, on_audio):
        self._ws, self._on_json, self._on_audio = ws, on_json, on_audio
        self._lock = asyncio.Lock()

    # Ghi nhật ký và gửi JSON sau khi đã giữ khóa.
    async def _json(self, body):
        self._on_json(body)
        await self._ws.send_text(json.dumps(body, ensure_ascii=False))

    # Gửi một thông điệp điều khiển độc lập.
    async def json(self, body):
        async with self._lock:
            await self._json(body)

    # Gửi audio liền kết quả; thông tin thứ tự được dùng để app bỏ phản hồi trễ.
    async def result(self, rid: int, reply: Reply, *, session_id=None, request_seq=None):
        body = {
            "type": "result",
            "request_id": rid,
            "intent": reply.intent.value if isinstance(reply.intent, Intent) else reply.intent,
            "text": reply.text,
            "confirmation_required": reply.confirmation_required,
        }
        if session_id is not None:
            body.update(session_id=session_id, request_seq=request_seq, expires_at=reply.expires_at)
        if reply.nlu_result:
            body["intents"] = reply.nlu_result.model_dump(mode="json")["intents"]
        if reply.parts:
            body["parts"] = [asdict(part) for part in reply.parts]
        async with self._lock:
            if reply.partial:
                await self._json(reply.partial)
            if reply.tts_fallback:
                await self._json(tts_fallback(rid, reply.text))
            if reply.audio:
                await self._ws.send_bytes(encode_frame(Kind.TTS, rid, reply.audio))
                self._on_audio(rid, len(reply.audio))
            await self._json(body)

    # Đóng socket một lần và bỏ qua trường hợp phía bên kia đã đóng.
    async def close(self, code: int):
        async with self._lock:
            try:
                await self._ws.close(code=code)
            except (WebSocketDisconnect, RuntimeError):
                pass
