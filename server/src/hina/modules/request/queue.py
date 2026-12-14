import asyncio
import hashlib
import secrets
from dataclasses import dataclass, replace

from hina.core.limits import ProcessingLimits
from hina.modules.request.dialogue import DialogueAction
from hina.modules.request.model import Reply
from hina.shared.pool import request_order
from hina.shared.text import normalize_words

TERMINAL = {"COMPLETED", "FAILED", "CANCELLED"}
BUSY_MESSAGE = "Đang xử lý yêu cầu trước, bạn chờ chút."


@dataclass
class SessionRequest:
    request_id: int
    request_seq: int
    fingerprint: str
    audio: bytes
    state: str = "ACCEPTED"
    task: asyncio.Task | None = None
    reply: Reply | None = None
    dialogue: object | None = None
    prompt: dict | None = None
    error: dict | None = None
    confirmation_id: str | None = None
    prompt_sent: bool = False
    response_watch: asyncio.Task | None = None


class SessionRequests:
    # Mỗi phiên xử lý một yêu cầu một lúc; Safety không đi qua đây.
    def __init__(self, session_id, limits: ProcessingLimits, process, send, send_reply):
        self.sid, self.limits = session_id, limits
        self._process, self._send, self._send_reply = process, send, send_reply
        self.requests: dict[int, SessionRequest] = {}
        self._next_seq = 0
        self._highest_id = 0
        self._drain_lock = asyncio.Lock()
        self._closed = False

    # Gắn thông tin phiên và thứ tự cho mọi phản hồi điều phối.
    async def event(self, entry: SessionRequest, kind: str, **data):
        await self._send(
            {
                "type": kind,
                "session_id": self.sid,
                "request_id": entry.request_id,
                "request_seq": entry.request_seq,
                **data,
            }
        )

    # Nhận mỗi yêu cầu một lần; đang xử lý thì từ chối yêu cầu mới.
    async def submit(self, rid: int, audio: bytes):
        fingerprint = hashlib.sha256(audio).hexdigest()
        existing = self.requests.get(rid)
        if existing is not None:
            if existing.fingerprint != fingerprint:
                await self.event(
                    existing,
                    "error",
                    code="REQUEST_ID_CONFLICT",
                    message="Mã yêu cầu đã được dùng với dữ liệu khác.",
                )
            else:
                await self.event(existing, "REQUEST_STATE", state=existing.state)
            return
        if rid <= self._highest_id:
            await self._send(
                {
                    "type": "error",
                    "request_id": rid,
                    "code": "INVALID_REQUEST",
                    "message": "Mã yêu cầu đã cũ. Bạn vui lòng tạo yêu cầu mới.",
                }
            )
            return
        self._highest_id = rid
        if any(entry.state not in (*TERMINAL, "RESPONDING") for entry in self.requests.values()):
            await self._send(
                {
                    "type": "error",
                    "request_id": rid,
                    "code": "REQUEST_BUSY",
                    "message": BUSY_MESSAGE,
                }
            )
            return
        # Người dùng đã ngắt lời đọc để hỏi câu mới: câu cũ coi như xong.
        for entry in list(self.requests.values()):
            if entry.state == "RESPONDING":
                await self.response_status(entry.request_id, "COMPLETED")
        self._next_seq += 1
        entry = SessionRequest(rid, self._next_seq, fingerprint, audio)
        self.requests[rid] = entry
        self._trim()
        self.start(entry)

    # Giới hạn lịch sử trong RAM; request_id đã cũ không được tiếp nhận lại sau khi dọn.
    def _trim(self):
        completed = [rid for rid, entry in self.requests.items() if entry.state in TERMINAL]
        while len(self.requests) > self.limits.queue_max_requests * 4 and completed:
            self.requests.pop(completed.pop(0))

    # Mã audio xác nhận có thứ tự riêng nhưng không trở thành tác vụ nghiệp vụ.
    def reserve_control(self, rid: int) -> bool:
        if rid <= self._highest_id:
            return False
        self._highest_id = rid
        return True

    # Chạy một tác vụ với ngữ cảnh thứ tự riêng, không khóa toàn bộ phiên.
    def start(self, entry: SessionRequest, *, action=None):
        entry.state, entry.prompt = "PROCESSING", None
        entry.task = asyncio.create_task(self._run(entry, action))

    # Chỉ đưa kết quả của tác vụ còn hiệu lực vào hàng đợi phản hồi.
    async def _run(self, entry, action):
        token = request_order.set(entry.request_seq)
        try:
            result = await self._process(entry, action)
            if self._closed or entry.state == "CANCELLED":
                return
            if isinstance(result, DialogueAction):
                entry.dialogue, entry.prompt = result.dialogue, dict(result.prompt)
                entry.confirmation_id = secrets.token_urlsafe(12)
                entry.prompt_sent = False
                entry.prompt.update(confirmation_id=entry.confirmation_id)
                entry.state = "WAITING_CLARIFICATION"
            else:
                entry.reply = result
                entry.state = "RESPONSE_READY"
            await self.drain()
        except asyncio.CancelledError:
            raise
        except Exception as error:
            if self._closed or entry.state == "CANCELLED":
                return
            entry.error = {
                "code": getattr(error, "code", "INTERNAL_ERROR"),
                "message": getattr(error, "message", "Có lỗi khi xử lý yêu cầu. Bạn vui lòng thử lại."),
            }
            entry.state = "RESPONSE_READY"
            await self.drain()
        finally:
            if entry.task is asyncio.current_task():
                entry.task = None
            request_order.reset(token)

    # Liên kết audio bổ sung có mã riêng với yêu cầu gốc đang chờ làm rõ.
    async def clarify(self, child_id: int, parent_id: int, confirmation_id: str, audio: bytes):
        entry = self.requests.get(parent_id)
        if (
            entry is None
            or entry.state != "WAITING_CLARIFICATION"
            or entry.confirmation_id != confirmation_id
            or child_id <= self._highest_id
        ):
            return False
        self._highest_id = child_id
        entry.audio = audio
        entry.confirmation_id = None
        self.start(entry)
        return True

    # Hủy riêng một yêu cầu, thu hồi worker và loại cả phản hồi chưa phát.
    async def cancel(self, rid: int, *, notify=True):
        entry = self.requests.get(rid)
        if entry is None or entry.state in TERMINAL:
            return
        entry.state = "CANCELLED"
        entry.audio, entry.reply, entry.dialogue, entry.prompt = b"", None, None, None
        tasks = [
            task
            for task in (entry.task, entry.response_watch)
            if task is not None and task is not asyncio.current_task() and not task.done()
        ]
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        if notify:
            await self.event(entry, "cancelled")
            await self.drain()

    # Câu tham chiếu "cái đó" dùng đối tượng của yêu cầu ngay trước.
    async def previous_target(self, entry: SessionRequest, text: str) -> str | None:
        normalized = f" {normalize_words(text)} "
        references = {"cai do", "vat do", "do vat do", "vua tim", "vua doc", "ket qua truoc"}
        if not any(f" {phrase} " in normalized for phrase in references):
            return None
        previous = [item for item in self.requests.values() if item.request_seq < entry.request_seq]
        if not previous:
            return None
        prior = previous[-1]
        if prior.error or not prior.reply or not prior.reply.nlu_result:
            return None
        targets = {item.target_obj for item in prior.reply.nlu_result.intents if item.target_obj}
        if len(targets) != 1:
            return None
        return "Đối tượng của yêu cầu trước: " + next(iter(targets))

    # Chỉ phát phản hồi theo thứ tự, mỗi lần một nội dung và chờ xác nhận hoàn tất.
    async def drain(self):
        async with self._drain_lock:
            if self._closed:
                return
            for entry in self.requests.values():
                if entry.state in TERMINAL:
                    continue
                if entry.state == "WAITING_CLARIFICATION":
                    if entry.prompt and not entry.prompt_sent:
                        await self._send(
                            entry.prompt | {"session_id": self.sid, "request_seq": entry.request_seq}
                        )
                        entry.prompt_sent = True
                    return
                if entry.state != "RESPONSE_READY":
                    return
                if entry.error:
                    entry.state, entry.audio = "FAILED", b""
                    await self.event(entry, "error", **entry.error)
                    continue
                entry.state = "RESPONDING"
                await self._send_reply(entry)
                if self._closed or entry.state != "RESPONDING" or entry.reply is None:
                    return
                entry.response_watch = asyncio.create_task(self._watch_response(entry))
                return

    # Đồng bộ khi ACK phát mất; không tự phát tiếp khi chưa biết trạng thái thiết bị.
    async def _watch_response(self, entry):
        estimated = (
            len(entry.reply.text) / self.limits.response_chars_per_second
            + self.limits.response_status_grace_s
        )
        await asyncio.sleep(estimated)
        while entry.state == "RESPONDING" and not self._closed:
            await self.event(entry, "RESPONSE_STATUS_REQUEST")
            await asyncio.sleep(self.limits.response_sync_timeout_s)

    # Chỉ xác nhận phản hồi đã được phát cho đúng yêu cầu.
    async def response_status(self, rid: int, state: str):
        entry = self.requests.get(rid)
        if entry is None or entry.state != "RESPONDING":
            return False
        if state not in {"COMPLETED", "FAILED", "PLAYING", "PAUSED"}:
            return False
        if state in {"COMPLETED", "FAILED"}:
            entry.state, entry.audio = state, b""
            if entry.reply:
                entry.reply = replace(entry.reply, audio=b"")
            if entry.response_watch:
                entry.response_watch.cancel()
            await self.drain()
        return True

    # Kết thúc phiên thu hồi tất cả tác vụ và dữ liệu còn giữ trong RAM.
    async def close(self):
        self._closed = True
        for rid in list(self.requests):
            await self.cancel(rid, notify=False)
        self.requests.clear()
