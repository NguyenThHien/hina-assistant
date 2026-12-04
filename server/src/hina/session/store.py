import asyncio
import secrets
import time
from dataclasses import dataclass, field


@dataclass(frozen=True)
class Session:
    id: str
    created_at: float = field(default_factory=time.time)
    ended: asyncio.Event = field(default_factory=asyncio.Event, compare=False, repr=False)


class InMemoryStore:
    # Phiên chỉ lưu trong RAM và mất khi server khởi động lại.
    # Giới hạn thời hạn và số phiên trong bộ nhớ.
    def __init__(self, ttl_s: float = 7200, max_sessions: int = 64) -> None:
        self._sessions: dict[str, Session] = {}
        self._ttl_s = ttl_s
        self._max_sessions = max_sessions

    # Dọn phiên hết hạn rồi tạo phiên mới.
    def create(self) -> Session:
        self._purge()
        if len(self._sessions) >= self._max_sessions:
            raise OverflowError("Đã đạt giới hạn số phiên.")
        s = Session(id=secrets.token_urlsafe(16))
        self._sessions[s.id] = s
        return s

    # Lấy phiên còn hiệu lực theo mã.
    def get(self, session_id: str) -> Session | None:
        self._purge()
        return self._sessions.get(session_id)

    # Xóa phiên nếu có và báo kết thúc cho kết nối.
    def delete(self, session_id: str) -> None:
        session = self._sessions.pop(session_id, None)
        if session is not None:
            session.ended.set()

    # Xóa các phiên đã hết thời hạn.
    def _purge(self) -> None:
        cutoff = time.time() - self._ttl_s
        for sid in [sid for sid, session in self._sessions.items() if session.created_at <= cutoff]:
            self.delete(sid)
