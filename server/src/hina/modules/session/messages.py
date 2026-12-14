# Thông điệp điều khiển dạng JSON từ App: mỗi loại một phương thức.
import json

from hina.modules.request.model import Reply
from hina.modules.session.model import ACTIVE
from hina.modules.session.view import tts_fallback

_RESPONSE_STATES = {"RESPONSE_COMPLETED": "COMPLETED", "RESPONSE_FAILED": "FAILED"}
_ALLOWED_BEFORE_ACTIVE = {"SESSION_READY", "ping", "client_state"}


class MessageRouter:
    def __init__(self, connection) -> None:
        self.connection = connection
        self._handlers = {
            "SESSION_READY": self._activate,
            "ping": self._ping,
            "SAFETY_ACK": self._safety_ack,
            "SAFETY_ENABLED": self._safety_enabled,
            "SAFETY_PLAYBACK_ERROR": self._safety_playback_error,
            "client_state": self._client_state,
            "request_context": self._request_context,
            "AUDIO_DECODE_ERROR": self._audio_decode_error,
            "cancel": self._cancel,
            "RESPONSE_COMPLETED": self._response_state,
            "RESPONSE_FAILED": self._response_state,
            "RESPONSE_STATUS": self._response_state,
            "RESPONSE_SYNC_REQUEST": self._response_sync,
            "CLARIFICATION_TIMEOUT": self._clarification_timeout,
            "CONFIRMATION_TIMEOUT": self._clarification_timeout,
            "confirm_end": self._confirm_end,
        }

    async def handle(self, text: str):
        connection = self.connection
        try:
            data = json.loads(text)
            if not isinstance(data, dict):
                raise ValueError
        except (ValueError, TypeError):
            await connection.error("INVALID_CONTROL", "Thông điệp điều khiển không hợp lệ.")
            return
        if not connection.lifecycle.current():
            return
        kind = data.get("type")
        if connection.lifecycle.session.state != ACTIVE and kind not in _ALLOWED_BEFORE_ACTIVE:
            await connection.error("SESSION_NOT_ACTIVE", "Phiên chưa được kích hoạt.")
            return
        handler = self._handlers.get(kind) if isinstance(kind, str) else None
        if handler is None:
            await self._invalid()
            return
        await handler(data)

    async def _invalid(self):
        await self.connection.error("INVALID_CONTROL", "Thao tác không hợp lệ hoặc không còn hiệu lực.")

    async def _activate(self, data):
        await self.connection.lifecycle.activate(data)

    async def _ping(self, data):
        await self.connection.lifecycle.refresh_safety()
        await self.connection.out.json(self.connection.lifecycle.status("pong"))

    async def _safety_ack(self, data):
        if not isinstance(data.get("alert_id"), str):
            await self._invalid()
            return
        self.connection.c.debug.add(
            self.connection.sid, None, "safety_playback", status="completed", alert_id=data["alert_id"]
        )
        self.connection.safety.acknowledge(data["alert_id"])

    async def _safety_enabled(self, data):
        if type(data.get("enabled")) is not bool:
            await self._invalid()
            return
        self.connection.c.debug.add(self.connection.sid, None, "safety_setting", input=data["enabled"])
        await self.connection.lifecycle.set_safety(data["enabled"])

    async def _safety_playback_error(self, data):
        self.connection.c.debug.add(self.connection.sid, None, "safety_playback", status="failed")

    async def _client_state(self, data):
        rid = data.get("request_id")
        if isinstance(data.get("state"), str) and isinstance(data.get("message"), str):
            self.connection.c.debug.add(
                self.connection.sid,
                rid if type(rid) is int else None,
                "mobile",
                state=data["state"][:32],
                message=data["message"][:500],
            )

    async def _request_context(self, data):
        if type(data.get("request_id")) is not int:
            await self._invalid()
            return
        await self.connection.audio_intake.remember_context(data["request_id"], data)

    async def _audio_decode_error(self, data):
        connection, rid = self.connection, data.get("request_id")
        entry = connection.requests.requests.get(rid) if type(rid) is int else None
        spoken = connection.response_text
        if entry is None or entry.state == "CANCELLED" or spoken is None or rid != spoken[0]:
            await connection.error(
                "INVALID_REQUEST",
                "Không tìm thấy nội dung của yêu cầu này.",
                rid if type(rid) is int else None,
            )
            return
        await connection.out.json(tts_fallback(rid, spoken[1]))

    async def _cancel(self, data):
        connection, rid = self.connection, data.get("request_id")
        if type(rid) is not int:
            await self._invalid()
            return
        if connection.response_text and rid == connection.response_text[0]:
            connection.response_text = None
        await connection.requests.cancel(rid)
        if rid not in connection.requests.requests:
            await connection.out.json({"type": "cancelled", "request_id": rid})

    async def _response_state(self, data):
        rid = data.get("request_id")
        if type(rid) is not int:
            await self._invalid()
            return
        state = _RESPONSE_STATES.get(data["type"], data.get("state"))
        await self.connection.requests.response_status(rid, state)

    async def _response_sync(self, data):
        connection = self.connection
        responding = next(
            (entry for entry in connection.requests.requests.values() if entry.state == "RESPONDING"), None
        )
        await connection.out.json(
            {
                "type": "RESPONSE_SYNC",
                "session_id": connection.sid,
                "expected_request_id": responding.request_id if responding else None,
                "expected_request_seq": responding.request_seq if responding else None,
            }
        )

    # Hết hạn làm rõ chỉ áp dụng khi mã yêu cầu và vòng hỏi khớp nhau.
    async def _clarification_timeout(self, data):
        connection, rid = self.connection, data.get("request_id")
        entry = connection.requests.requests.get(rid) if type(rid) is int else None
        if entry is None or entry.state != "WAITING_CLARIFICATION" or type(data.get("prompt_id")) is not int:
            await connection.error("INVALID_CONTROL", "Thông điệp không khớp yêu cầu đang chờ.")
            return
        try:
            action = entry.dialogue.timeout(data["type"], data["prompt_id"])
        except ValueError:
            await connection.error("INVALID_CONTROL", "Thông điệp không khớp câu hỏi đang chờ.")
            return
        except Exception as error:
            entry.error = {
                "code": getattr(error, "code", "NLU_PROCESSING_ERROR"),
                "message": getattr(error, "message", "Hina chưa xử lý được câu trả lời."),
            }
            entry.state = "RESPONSE_READY"
            await connection.requests.drain()
            return
        connection.requests.start(entry, action=action)

    async def _confirm_end(self, data):
        connection = self.connection
        if type(data.get("confirmed")) is not bool or not connection.confirming:
            await self._invalid()
        elif data["confirmed"]:
            await connection.finish(0)
        else:
            connection.confirming = False
            await connection.out.result(0, Reply("CONTINUE_SESSION", "Mình tiếp tục hỗ trợ bạn.", b""))
