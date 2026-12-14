# Chạy một yêu cầu trong hàng đợi qua pipeline và gửi câu trả lời về App.
import asyncio
import time
from dataclasses import replace
from functools import partial

from hina.modules.request.model import RequestError
from hina.shared.pool import QueueBusy

_BUSY = "Hina chưa thể xử lý yêu cầu này do hệ thống đang bận. Bạn vui lòng thử lại."
_STALE = "Thông tin hình ảnh trước đó không còn cập nhật. Bạn vui lòng đưa ra yêu cầu lại."


class RequestWorker:
    def __init__(self, connection) -> None:
        self.connection = connection

    async def process(self, entry, action=None):
        connection = self.connection
        pipeline, settings = connection.c.pipeline, connection.c.settings
        note = partial(connection.c.debug.add, connection.sid, entry.request_id)
        try:
            async with asyncio.timeout(settings.request_timeout_s):
                if action is not None:
                    return await pipeline.resolve(action, note, image_source=connection.frames.capture)
                received = {
                    "audio_bytes": len(entry.audio),
                    "image_bytes": len(connection.latest_image or b""),
                }
                note("recv:audio", input=received, status="completed")
                audio = await pipeline.speech_input.prepare(entry.audio, note)
                connection.c.debug.audio(connection.sid, entry.request_id, audio, connection.latest_image)
                return await pipeline.handle(
                    audio,
                    connection.latest_image,
                    note,
                    awaiting_confirmation=connection.confirming,
                    request_id=entry.request_id,
                    dialogue=entry.dialogue,
                    image_source=connection.frames.capture,
                    context_source=partial(connection.requests.previous_target, entry),
                )
        except QueueBusy:
            return await pipeline.speech_output.reply("UNKNOWN", _BUSY)
        except TimeoutError:
            raise RequestError("MODEL_TIMEOUT", "Máy chủ phản hồi chậm. Bạn vui lòng thử lại.") from None

    async def send_reply(self, entry):
        connection = self.connection
        if not connection.lifecycle.current():
            return
        reply = entry.reply = self._drop_stale(entry.reply)
        connection.response_text = entry.request_id, reply.text
        if reply.end_session:
            await connection.finish(entry.request_id, reply)
            return
        connection.confirming = reply.confirmation_required
        await connection.out.result(
            entry.request_id, reply, session_id=connection.sid, request_seq=entry.request_seq
        )

    # Nội dung hết hiệu lực được thay bằng thông báo, không phát vị trí cũ.
    @staticmethod
    def _drop_stale(reply):
        now = time.time()
        if reply.expires_at is None or reply.expires_at >= now:
            return reply
        current = [part for part in reply.parts if part.expires_at is None or part.expires_at >= now]
        return replace(
            reply,
            text="\n".join([*(part.text for part in current), _STALE]),
            audio=b"",
            tts_fallback=True,
            expires_at=None,
            parts=tuple(current),
        )
