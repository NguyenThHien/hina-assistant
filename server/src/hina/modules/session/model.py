import asyncio
import secrets
import time
from dataclasses import dataclass, field

WAITING_CONNECTION = "WAITING_CONNECTION"
WAITING_ACTIVATION = "WAITING_ACTIVATION"
ACTIVE = "ACTIVE"
INTERRUPTED = "INTERRUPTED"
ENDED = "ENDED"
EXPIRED = "EXPIRED"
TERMINAL = {ENDED, EXPIRED}


# Dọn phiên hết hạn dù App không gửi thêm yêu cầu.
async def cleanup_sessions(store, interval):
    while True:
        await asyncio.sleep(interval)
        store.purge()


@dataclass
class Session:
    id: str
    created_at: float
    config: dict = field(default_factory=lambda: {"safety_enabled": True})
    request_id: str | None = None
    original_config: dict = field(default_factory=dict)
    state: str = WAITING_CONNECTION
    connection_id: str | None = None
    interrupted_at: float | None = None
    safety_available: bool = False
    token: str | None = None
    ended: asyncio.Event = field(default_factory=asyncio.Event, repr=False)
    replaced: asyncio.Event = field(default_factory=asyncio.Event, repr=False)
    resource: object | None = field(default=None, repr=False)


class InMemoryStore:
    # Giữ phiên trong RAM và tách hạn nối lại khỏi hạn xác thực.
    def __init__(self, ttl_s=7200, max_sessions=64, reconnect_ttl_s=180):
        self._sessions = {}
        self._requests = {}
        self._ttl_s, self._max_sessions = ttl_s, max_sessions
        self._reconnect_ttl_s = reconnect_ttl_s

    # Cùng mã và cấu hình luôn trả cùng phiên cho đến hết hạn xác thực.
    def create(self, request_id=None, config=None):
        self.purge()
        config = dict(config or {"safety_enabled": True})
        if request_id in self._requests:
            session = self._sessions[self._requests[request_id]]
            if session.original_config != config:
                raise ValueError("Mã yêu cầu đã dùng với cấu hình khác.")
            return session
        if not self.accepting:
            raise OverflowError("Đã đạt giới hạn số phiên.")
        session = Session(secrets.token_urlsafe(16), time.time(), config, request_id)
        session.original_config = dict(config)
        self._sessions[session.id] = session
        if request_id is not None:
            self._requests[request_id] = session.id
        return session

    # Chỉ tính phiên chưa kết thúc vào giới hạn tài nguyên.
    @property
    def accepting(self):
        self.purge()
        return sum(s.state not in TERMINAL for s in self._sessions.values()) < self._max_sessions

    # Đọc trạng thái kể cả phiên đã kết thúc trong thời hạn lưu mã yêu cầu.
    def inspect(self, session_id):
        self.purge()
        return self._sessions.get(session_id)

    # Chỉ trả phiên còn hiệu lực cho gateway.
    def get(self, session_id):
        session = self.inspect(session_id)
        return session if session and session.state not in TERMINAL else None

    # Cấp mã mới và đánh thức socket cũ trước khi tiếp nhận dữ liệu mới.
    def connect(self, session_id):
        session = self.get(session_id)
        if session is None:
            raise ValueError("Phiên không còn hiệu lực.")
        session.replaced.set()
        session.replaced = asyncio.Event()
        session.connection_id = secrets.token_urlsafe(16)
        session.state = WAITING_ACTIVATION
        session.interrupted_at = None
        session.safety_available = False
        return session.connection_id

    # Socket cũ đóng muộn không được thay đổi trạng thái của socket mới.
    def interrupt(self, session_id, connection_id):
        session = self.get(session_id)
        if session is not None and session.connection_id == connection_id:
            session.state = INTERRUPTED
            session.interrupted_at = time.time()
            session.safety_available = False
            session.resource = None

    # Kết thúc ngay và báo vòng nhận thu hồi công việc đang chờ.
    def delete(self, session_id):
        session = self._sessions.get(session_id)
        if session is not None and session.state not in TERMINAL:
            session.state = ENDED
            session.safety_available = False
            session.ended.set()

    # Hết hạn phiên gián đoạn và giới hạn cả lịch sử yêu cầu trong RAM.
    def purge(self):
        now = time.time()
        for sid, session in list(self._sessions.items()):
            lifetime_over = now - session.created_at >= self._ttl_s
            disconnected_over = (
                session.interrupted_at is not None and now - session.interrupted_at >= self._reconnect_ttl_s
            )
            if lifetime_over or disconnected_over:
                if session.state not in TERMINAL:
                    session.state = EXPIRED
                    session.safety_available = False
                    session.ended.set()
            if lifetime_over:
                self._sessions.pop(sid)
                if session.request_id is not None:
                    self._requests.pop(session.request_id, None)
