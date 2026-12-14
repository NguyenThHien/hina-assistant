# Một kết nối WebSocket: ghép các thành phần của phiên và chuyển dữ liệu đến đúng nơi.
from functools import partial

from hina.modules.request.commands import GOODBYE
from hina.modules.request.controller import AudioIntake
from hina.modules.request.model import Reply
from hina.modules.request.queue import SessionRequests
from hina.modules.request.worker import RequestWorker
from hina.modules.safety.service import SafetyMonitor
from hina.modules.safety.toggle import SafetyChoice
from hina.modules.session.frame_cache import FrameCache
from hina.modules.session.frames import FrameIntake
from hina.modules.session.messages import MessageRouter
from hina.modules.session.model import ACTIVE
from hina.modules.session.protocol import Kind, ProtocolError, decode_frame
from hina.modules.session.service import ConnectionLifecycle


class SessionConnection:
    def __init__(self, container, outbox, session_id, connection_id):
        self.c, self.out, self.sid = container, outbox, session_id
        self.lifecycle = ConnectionLifecycle(self, container.store.get(session_id), connection_id)
        self.ended = False
        self.confirming = False
        self.latest_image = None
        self.response_text = None
        self.frames = FrameCache(container.settings)
        self.safety = SafetyMonitor(
            container.ai.safety_detector,
            outbox.json,
            limits=container.settings,
            note=partial(container.debug.add, session_id, None),
        )
        self.safety.enabled = False
        worker = RequestWorker(self)
        self.requests = SessionRequests(
            session_id, container.settings, worker.process, outbox.json, worker.send_reply
        )
        self.safety_choice = SafetyChoice(self)
        self.frame_intake = FrameIntake(self)
        self.audio_intake = AudioIntake(self, self.safety_choice)
        self.controls = MessageRouter(self)

    # Trả mã lỗi và thông báo bằng tiếng Việt, không gửi chi tiết API.
    async def error(self, code, message, rid=None):
        body = {"type": "error", "code": code, "message": message}
        if rid is not None:
            body["request_id"] = rid
        await self.out.json(body)

    async def binary(self, data: bytes):
        if not self.lifecycle.current():
            return
        try:
            kind, rid, payload = decode_frame(data, max_bytes=self.c.settings.max_frame_bytes)
        except ProtocolError:
            await self.error("INVALID_FRAME", "Dữ liệu truyền không hợp lệ. Bạn thử lại nhé.")
            return
        if self.lifecycle.session.state != ACTIVE and kind != Kind.TIMED_IMAGE:
            await self.error("SESSION_NOT_ACTIVE", "Phiên chưa được kích hoạt.", rid)
        elif kind == Kind.TIMED_IMAGE:
            await self.frame_intake.accept(rid, payload)
        elif kind == Kind.AUDIO:
            await self.out.json({"type": "AUDIO_RECEIVED", "request_id": rid})
            await self.audio_intake.accept(rid, payload)
        else:
            await self.error("INVALID_KIND", "Loại dữ liệu không hợp lệ.", rid)

    async def control(self, text: str):
        await self.controls.handle(text)

    # Gửi lời kết và dừng toàn bộ công việc thuộc phiên đã kết thúc.
    async def finish(self, rid, reply=None):
        self.c.store.delete(self.sid)
        self.ended, self.confirming = True, False
        await self.requests.close()
        await self.out.result(rid, reply or Reply("END_SESSION", GOODBYE, b"", end_session=True))
        await self.out.json({"type": "session_ended"})
        await self.out.close(1000)

    # Dọn tác vụ và dữ liệu riêng tư khi socket đóng.
    async def close(self):
        self.ended = True
        if self.lifecycle.session.resource is self:
            self.lifecycle.session.resource = None
        self.latest_image = None
        self.lifecycle.image = None
        self.lifecycle.captured_at = None
        await self.safety.close()
        self.frames.clear()
        self.response_text = None
        self.audio_intake.clear()
        await self.requests.close()
        await self.safety_choice.close()
