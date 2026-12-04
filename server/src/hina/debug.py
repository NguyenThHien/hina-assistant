# Giữ sự kiện và ảnh mới nhất trong bộ nhớ cho trang /debug.

import time
from collections import deque
from dataclasses import asdict, is_dataclass
from enum import Enum

from hina.preprocess.audio import prepare_audio

MAX_EVENTS = 500
MAX_TEXT = 2000
MAX_ITEMS = 64


# Giới hạn dữ liệu lồng nhau; không đưa nhị phân hoặc đối tượng model vào JSON.
def _clean(value: object, depth: int = 0) -> object:
    if depth > 8:
        return "…"
    if isinstance(value, Enum):
        return value.name
    if is_dataclass(value) and not isinstance(value, type):
        return _clean(asdict(value), depth + 1)
    if isinstance(value, bytes):
        return {"bytes": len(value)}
    if isinstance(value, str):
        return value[:MAX_TEXT]
    if isinstance(value, dict):
        return {str(k): _clean(v, depth + 1) for k, v in list(value.items())[:MAX_ITEMS]}
    if isinstance(value, (tuple, list)):
        return [_clean(v, depth + 1) for v in value[:MAX_ITEMS]]
    return value


class DebugLog:
    # Khởi tạo bộ đệm sự kiện và ảnh gỡ lỗi.
    def __init__(self, enabled: bool, max_events: int = MAX_EVENTS) -> None:
        self.enabled = enabled
        self._events: deque[dict] = deque(maxlen=max_events)
        self._seq = 0
        self._frames: dict[str, dict] = {}  # sid -> {count, at, jpeg}
        self._active: dict[str, dict] = {}
        self._audio: dict[str, tuple[int, bytes]] = {}
        self._questions: dict[str, tuple[int, bytes]] = {}

    # Ghi sự kiện và rút gọn chuỗi dài.
    def add(self, sid: str, rid: int | None, stage: str, **data: object) -> None:
        if not self.enabled:
            return
        self._seq += 1
        clean = {k: _clean(v) for k, v in data.items()}
        head = {"seq": self._seq, "t": time.time(), "sid": sid, "rid": rid, "stage": stage}
        self._events.append(head | clean)
        if (
            stage == "connect"
            or stage == "recv:audio"
            or (stage.endswith(":start") and not stage.startswith("safety"))
            or stage in {"mobile", "send:result", "send:error"}
        ):
            self._active.setdefault(sid, {}).update(
                stage=stage,
                status=data.get("status", data.get("state", "")),
                rid=rid,
                updated_at=head["t"],
                message=data.get("message", ""),
            )

    # Giữ bản thu mới nhất để nghe lại câu đầu vào khi đối chiếu ASR.
    def audio(self, sid: str, rid: int, pcm: bytes, image: bytes | None = None) -> None:
        if self.enabled:
            self._audio[sid] = (rid, prepare_audio(pcm))
            self._questions.pop(sid, None)
            if image is not None:
                self._questions[sid] = (rid, image)

    # Chỉ trả bản thu đúng lượt đang được giữ trong bộ nhớ.
    def latest_audio(self, sid: str, rid: int) -> bytes | None:
        saved = self._audio.get(sid)
        return saved[1] if saved is not None and saved[0] == rid else None

    # Lưu ảnh mới nhất của phiên.
    def frame(self, sid: str, jpeg: bytes) -> None:
        if not self.enabled:
            return
        f = self._frames.setdefault(sid, {"count": 0})
        f.update(count=f["count"] + 1, at=time.time(), jpeg=jpeg, bytes=len(jpeg))

    # Xóa ảnh khi phiên kết thúc.
    def forget(self, sid: str) -> None:
        self._frames.pop(sid, None)
        self._active.pop(sid, None)
        self._audio.pop(sid, None)
        self._questions.pop(sid, None)

    # Lấy sự kiện sau số thứ tự đã đọc.
    def events(self, after: int = 0) -> list[dict]:
        return [e for e in self._events if e["seq"] > after]

    @property
    def sequence(self) -> int:
        return self._seq

    # Lấy thông tin phiên, không kèm dữ liệu ảnh.
    def sessions(self) -> dict[str, dict]:
        return {
            sid: {k: v for k, v in self._frames.get(sid, {}).items() if k != "jpeg"}
            | state
            | {
                "audio_rid": self._audio[sid][0] if sid in self._audio else None,
                "image_rid": self._questions[sid][0] if sid in self._questions else None,
            }
            for sid, state in self._active.items()
        }

    # Lấy ảnh mới nhất của phiên nếu có.
    def latest_frame(self, sid: str, rid: int | None = None) -> bytes | None:
        if rid is not None:
            saved = self._questions.get(sid)
            return saved[1] if saved is not None and saved[0] == rid else None
        return self._frames.get(sid, {}).get("jpeg")
