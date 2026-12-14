# Nhận âm thanh: phân biệt yêu cầu mới, câu trả lời làm rõ và câu bật cảnh báo.
import hashlib


class AudioIntake:
    def __init__(self, connection, safety_choice) -> None:
        self.connection = connection
        self._safety_choice = safety_choice
        self._contexts: dict[int, dict] = {}
        self._links: dict[int, tuple[str, int]] = {}

    # App báo trước âm thanh sắp gửi thuộc về câu hỏi nào.
    async def remember_context(self, rid: int, data: dict):
        if len(self._contexts) >= self.connection.c.settings.queue_max_requests:
            await self.connection.error("INVALID_CONTROL", "Có quá nhiều thông tin yêu cầu đang chờ.", rid)
        elif data.get("purpose") == "SAFETY_ENABLE":
            self._contexts[rid] = {"purpose": "SAFETY_ENABLE"}
        elif isinstance(data.get("confirmation_id"), str) and (
            data.get("parent_request_id") is None or type(data.get("parent_request_id")) is int
        ):
            self._contexts[rid] = data

    async def accept(self, rid: int, payload: bytes):
        connection, requests = self.connection, self.connection.requests
        if not rid:
            await connection.error("INVALID_REQUEST", "Mã yêu cầu không hợp lệ.", rid)
            return
        fingerprint = hashlib.sha256(payload).hexdigest()
        if rid in self._links:
            await self._repeat(rid, fingerprint)
            return
        context = self._contexts.pop(rid, {})
        parent_id = context.get("parent_request_id")
        if context.get("purpose") == "SAFETY_ENABLE":
            if not requests.reserve_control(rid):
                await connection.error("INVALID_REQUEST", "Mã yêu cầu xác nhận đã cũ.", rid)
                return
            self._safety_choice.start(payload, rid)
        elif parent_id is None:
            await requests.submit(rid, payload)
        elif not await requests.clarify(rid, parent_id, context.get("confirmation_id"), payload):
            await connection.error("INVALID_REQUEST", "Phản hồi không khớp câu hỏi đang chờ.", rid)
        else:
            self._remember(rid, fingerprint, parent_id)

    async def _repeat(self, rid: int, fingerprint: str):
        connection = self.connection
        original, root = self._links[rid]
        if fingerprint != original:
            await connection.error("REQUEST_ID_CONFLICT", "Mã yêu cầu đã được dùng với dữ liệu khác.", rid)
            return
        entry = connection.requests.requests.get(root)
        await connection.out.json(
            {
                "type": "REQUEST_STATE",
                "request_id": rid,
                "parent_request_id": root,
                "state": entry.state if entry else "COMPLETED",
            }
        )

    # Lưu dấu vân tay giới hạn cho audio điều khiển, không giữ lại dữ liệu âm thanh.
    def _remember(self, rid, fingerprint, root):
        self._links[rid] = fingerprint, root
        while len(self._links) > self.connection.c.settings.queue_max_requests * 4:
            self._links.pop(next(iter(self._links)))

    def clear(self):
        self._contexts.clear()
        self._links.clear()
