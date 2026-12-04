# Phiên đã xác thực với lượt hỏi đáp và tác vụ an toàn độc lập.

import asyncio
import json
import logging
from collections.abc import Callable
from functools import partial

from anyio import CancelScope
from fastapi import APIRouter, WebSocket
from starlette.websockets import WebSocketDisconnect

from hina.ai.base import Intent
from hina.container import Container
from hina.gateway.auth import AuthError, bearer, verify
from hina.gateway.protocol import Kind, ProtocolError, decode_frame, encode_frame
from hina.orchestrator.router import END_PROMPT, GOODBYE, Reply
from hina.preprocess.audio import validate_audio
from hina.preprocess.image import CropError, prepare_image
from hina.safety.monitor import SafetyMonitor

log = logging.getLogger(__name__)
router = APIRouter()
WS_POLICY_VIOLATION = 1008
WS_NORMAL_CLOSURE = 1000


# Giữ âm thanh và kết quả JSON liền nhau khi có cảnh báo đồng thời.
class _Outbox:
    # Khởi tạo kết nối, khóa gửi và hàm ghi nhật ký.
    def __init__(
        self,
        ws: WebSocket,
        on_json: Callable[[dict], None],
        on_audio: Callable[[int, int], None],
    ) -> None:
        self._ws = ws
        self._lock = asyncio.Lock()
        self._on_json = on_json
        self._on_audio = on_audio

    # Gửi JSON khi đã giữ khóa ghi kết nối.
    async def _json(self, obj: dict) -> None:
        self._on_json(obj)
        await self._ws.send_text(json.dumps(obj, ensure_ascii=False))

    # Gửi trạng thái, cảnh báo hoặc lỗi qua kết nối.
    async def json(self, obj: dict) -> None:
        async with self._lock:
            await self._json(obj)

    # Gửi âm thanh liền với kết quả tương ứng.
    async def result(self, rid: int, reply: Reply) -> None:
        intent = reply.intent.name if isinstance(reply.intent, Intent) else reply.intent
        body = {
            "type": "result",
            "request_id": rid,
            "intent": intent,
            "text": reply.text,
            "confirmation_required": reply.confirmation_required,
        }
        if isinstance(reply.intent, Intent):
            body["intent_id"] = int(reply.intent)
        if reply.warning:
            body["warning"] = reply.warning
        async with self._lock:
            if reply.audio:
                await self._ws.send_bytes(encode_frame(Kind.TTS, rid, reply.audio))
                self._on_audio(rid, len(reply.audio))
            await self._json(body)

    # Đóng kết nối và bỏ qua trường hợp đã ngắt.
    async def close(self, code: int) -> None:
        async with self._lock:
            try:
                await self._ws.close(code=code)
            except (WebSocketDisconnect, RuntimeError):
                pass


# Quản lý tác vụ và dữ liệu trong vòng đời một kết nối.
class _Connection:
    # Khởi tạo trạng thái lượt hỏi đáp và bộ giám sát vật cản.
    def __init__(self, c: Container, out: _Outbox, sid: str) -> None:
        self.c, self.out, self.sid = c, out, sid
        self.pending: asyncio.Task | None = None
        self.pending_id: int | None = None
        self.confirming = False
        self.ended = False
        self.latest_image: bytes | None = None
        self.asked_image: tuple[int, bytes | None] = (0, None)
        self.last_request_id = 0
        self.safety = SafetyMonitor(
            c.ai.detector,
            out.json,
            frame_timeout_s=c.settings.safety_frame_timeout_s,
            clear_frames=c.settings.safety_clear_frames,
            min_confidence=c.settings.safety_min_confidence,
            note=partial(c.debug.add, sid, None),
        )

    # Hủy và chờ lượt hiện tại dừng trước lượt tiếp theo.
    async def cancel(self) -> None:
        task, self.pending = self.pending, None
        rid = self.pending_id
        self.pending_id = None
        if task is not None and not task.done():
            self.c.debug.add(self.sid, rid, "cancel", status="cancelled")
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)

    # Gửi xác nhận kết thúc và đóng kết nối.
    async def finish(self, rid: int) -> None:
        self.c.debug.add(self.sid, rid, "session:end", reason="confirmed", status="completed")
        self.ended = True
        self.confirming = False
        await self.out.result(rid, Reply(Intent.END_SESSION, GOODBYE, b"", end_session=True))
        await self.out.json({"type": "session_ended"})
        await self.out.close(WS_NORMAL_CLOSURE)

    # Kiểm tra và xử lý thông điệp điều khiển.
    async def control(self, text: str) -> None:
        try:
            data = json.loads(text)
        except json.JSONDecodeError:
            data = None
        if not isinstance(data, dict):
            await self.error("INVALID_CONTROL", "Thông điệp điều khiển không hợp lệ.")
            return
        kind = data.get("type")
        if kind == "ping":
            await self.out.json({"type": "pong"})
        elif (
            kind == "client_state"
            and isinstance(data.get("state"), str)
            and isinstance(data.get("message"), str)
        ):
            rid = data.get("request_id")
            self.c.debug.add(
                self.sid,
                rid if type(rid) is int else None,
                "mobile",
                state=data["state"][:32],
                message=data["message"][:500],
            )
        elif kind == "cancel" and type(data.get("request_id")) is int:
            if data["request_id"] == self.pending_id:
                await self.cancel()
            await self.out.json({"type": "cancelled", "request_id": data["request_id"]})
        elif kind == "end_session":
            self.c.debug.add(
                self.sid, self.pending_id, "recv:end", reason="button", status="confirmation_required"
            )
            await self.cancel()
            self.confirming = True
            await self.out.result(0, Reply(Intent.END_SESSION, END_PROMPT, b"", confirmation_required=True))
        elif kind == "confirm_end" and type(data.get("confirmed")) is bool and self.confirming:
            self.c.debug.add(self.sid, self.pending_id, "recv:confirmation", confirmed=data["confirmed"])
            await self.cancel()
            if data["confirmed"]:
                await self.finish(0)
            else:
                self.confirming = False
                await self.out.result(0, Reply("CONTINUE_SESSION", "Mình tiếp tục hỗ trợ bạn.", b""))
        else:
            await self.error("INVALID_CONTROL", "Chưa có yêu cầu xác nhận hoặc thao tác không hợp lệ.")

    # Gửi thông báo lỗi an toàn bằng tiếng Việt.
    async def error(self, code: str, message: str, rid: int | None = None) -> None:
        body = {"type": "error", "code": code, "message": message}
        if rid is not None:
            body["request_id"] = rid
        await self.out.json(body)

    # Kiểm tra khung và dữ liệu trước khi xử lý mô hình.
    async def binary(self, data: bytes) -> None:
        try:
            kind, rid, payload = decode_frame(data)
        except ProtocolError:
            await self.error("INVALID_FRAME", "Dữ liệu truyền không hợp lệ. Bạn thử lại nhé.")
            return
        if kind is Kind.IMAGE:
            try:
                image = await asyncio.to_thread(prepare_image, payload, self.c.settings.image_max_side)
            except CropError:
                await self.error("INVALID_IMAGE", "Ảnh bị lỗi. Bạn giữ máy ổn định và chụp lại nhé.", rid)
                return
            self.latest_image = image
            if rid:
                self.asked_image = (rid, image)
            self.safety.submit(image)
            self.c.debug.frame(self.sid, image)
        elif kind is Kind.AUDIO:
            if not payload or len(payload) > self.c.settings.max_audio_seconds * 32000 + 4096:
                await self.error(
                    "INVALID_AUDIO", "Âm thanh rỗng hoặc quá dài. Bạn nói lại ngắn hơn nhé.", rid
                )
                return
            try:
                validate_audio(payload, self.c.settings.max_audio_seconds)
            except ValueError:
                await self.error("INVALID_AUDIO", "Âm thanh không đúng định dạng. Bạn ghi âm lại nhé.", rid)
                return
            if not rid or rid <= self.last_request_id:
                await self.error("INVALID_REQUEST", "Yêu cầu đã cũ. Bạn thử lại nhé.", rid)
                return
            if self.pending is not None and not self.pending.done():
                await self.error("SERVER_BUSY", "Mình đang xử lý câu trước, bạn chờ một chút nhé.", rid)
                return
            self.last_request_id = rid
            image = self.asked_image[1] if self.asked_image[0] == rid else self.latest_image
            self.asked_image = (0, None)
            self.c.debug.add(self.sid, rid, "recv:audio", bytes=len(payload), image_bytes=len(image or b""))
            self.c.debug.audio(self.sid, rid, payload, image)
            self.pending_id = rid
            self.pending = asyncio.create_task(self.answer(rid, payload, image))
        else:
            await self.error("INVALID_KIND", "Loại dữ liệu không hợp lệ.", rid)

    # Giới hạn thời gian xử lý và bỏ kết quả của lượt đã hủy.
    async def answer(self, rid: int, audio: bytes, image: bytes | None) -> None:
        try:
            async with asyncio.timeout(self.c.settings.request_timeout_s):
                reply = await self.c.orchestrator.handle(
                    audio,
                    image,
                    partial(self.c.debug.add, self.sid, rid),
                    awaiting_confirmation=self.confirming,
                )
            if self.ended or self.pending_id != rid or self.c.store.get(self.sid) is None:
                self.c.debug.add(
                    self.sid, rid, "discard", reason="request_no_longer_active", status="cancelled"
                )
                return
            if reply.end_session:
                await self.finish(rid)
            else:
                self.confirming = reply.confirmation_required
                await self.out.result(rid, reply)
        except TimeoutError:
            await self.error("MODEL_TIMEOUT", "Máy chủ đang bận hoặc phản hồi chậm. Bạn thử lại nhé.", rid)
        except (WebSocketDisconnect, RuntimeError):
            return
        except Exception:
            log.exception("Xử lý lượt hỏi đáp thất bại.")
            await self.error("INTERNAL_ERROR", "Có lỗi khi xử lý. Bạn thử lại nhé.", rid)
        finally:
            if self.pending_id == rid:
                self.pending_id = None


# Xác thực kết nối và thu hồi tác vụ khi phiên kết thúc.
@router.websocket("/ws")
async def ws_endpoint(ws: WebSocket) -> None:
    c: Container = ws.app.state.container
    try:
        token = bearer(ws.headers.get("authorization"))
        sid = verify(token, c.settings.jwt_secret)
        session = c.store.get(sid)
        if session is None:
            raise AuthError("Không tìm thấy phiên.")
    except AuthError:
        await ws.close(code=WS_POLICY_VIOLATION)
        return
    await ws.accept()
    c.debug.add(sid, None, "connect")
    out = _Outbox(
        ws,
        lambda obj: c.debug.add(sid, obj.get("request_id"), f"send:{obj.get('type')}", **obj),
        lambda rid, size: c.debug.add(sid, rid, "send:tts", bytes=size),
    )
    connection = _Connection(c, out, sid)
    safety_task = asyncio.create_task(connection.safety.run())
    revoked_task = asyncio.create_task(session.ended.wait())
    receive_task: asyncio.Task | None = None
    close_reason = "client_disconnected"
    try:
        while not connection.ended:
            receive_task = asyncio.create_task(ws.receive())
            done, _ = await asyncio.wait(
                {receive_task, revoked_task},
                timeout=c.settings.socket_idle_timeout_s,
                return_when=asyncio.FIRST_COMPLETED,
            )
            if revoked_task in done:
                close_reason = "session_deleted"
                await out.close(WS_NORMAL_CLOSURE)
                break
            if not done:
                close_reason = "heartbeat_timeout"
                await out.json(
                    {"type": "error", "code": "CONNECTION_IDLE", "message": "Kết nối bị gián đoạn."}
                )
                await out.close(WS_POLICY_VIOLATION)
                break
            message = receive_task.result()
            if message["type"] == "websocket.disconnect":
                break
            try:
                verify(token, c.settings.jwt_secret)
                if c.store.get(sid) is None:
                    raise AuthError("Phiên đã kết thúc.")
            except AuthError:
                close_reason = "session_expired"
                await out.close(WS_POLICY_VIOLATION)
                break
            if message.get("bytes") is not None:
                await connection.binary(message["bytes"])
            elif message.get("text") is not None:
                await connection.control(message["text"])
        if connection.ended:
            close_reason = "confirmed"
    except (WebSocketDisconnect, RuntimeError):
        close_reason = "socket_closed"
    finally:
        # Thu hồi phiên trước khi chờ để tránh tác vụ dọn dẹp bị hủy lúc tắt ASGI.
        connection.ended = True
        c.store.delete(sid)
        c.debug.add(sid, None, "disconnect", reason=close_reason)
        c.debug.forget(sid)
        tasks = [safety_task, revoked_task]
        if connection.pending is not None:
            tasks.append(connection.pending)
        if receive_task is not None:
            tasks.append(receive_task)
        for task in tasks:
            task.cancel()
        # ASGI có thể hủy phạm vi trong lúc chờ; vẫn để tác vụ con dọn dẹp xong.
        with CancelScope(shield=True):
            await asyncio.gather(*tasks, return_exceptions=True)
