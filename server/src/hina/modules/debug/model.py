# Giữ sự kiện và ảnh mới nhất trong bộ nhớ cho trang /debug.

import time
from collections import OrderedDict, deque
from dataclasses import asdict, is_dataclass
from enum import Enum

from pydantic import BaseModel

from hina.shared.audio import prepare_audio

MAX_EVENTS = 500
MAX_TEXT = 2000
MAX_ITEMS = 64
MAX_MEDIA = 10  # số lượt gần nhất còn giữ ảnh và bản thu


# Giới hạn dữ liệu lồng nhau; không đưa nhị phân hoặc đối tượng model vào JSON.
def _clean(value: object, depth: int = 0) -> object:
    if depth > 8:
        return "…"
    if isinstance(value, Enum):
        return value.name
    if isinstance(value, BaseModel):
        return _clean(value.model_dump(mode="json"), depth + 1)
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
        self._media: OrderedDict[tuple[str, int], dict[str, bytes]] = OrderedDict()
        self._safety: dict[str, dict] = {}  # khung cảnh báo mới nhất của mỗi phiên
        self._safety_frames: dict[str, bytes] = {}

    # Ghi sự kiện và rút gọn chuỗi dài.
    def add(self, sid: str, rid: int | None, stage: str, **data: object) -> None:
        if not self.enabled or stage == "send:pong":
            return
        if stage == "safety":
            self._add_safety(sid, data)
            return
        for kind in ("image", "audio"):
            if isinstance(data.get(kind), bytes):
                self._keep(sid, rid, kind, data[kind])
        self._append(sid, rid, stage, data)

    def _append(self, sid: str, rid: int | None, stage: str, data: dict) -> None:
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

    # Mỗi khung cảnh báo chỉ thay bản mới nhất; danh sách chỉ ghi khi đổi trạng thái hoặc có cảnh báo.
    def _add_safety(self, sid: str, data: dict) -> None:
        image = data.pop("image", None)
        if image is not None:
            self._safety_frames[sid] = image
        previous = self._safety.get(sid, {}).get("status")
        current = {k: _clean(v) for k, v in data.items()} | {"at": time.time()}
        self._safety[sid] = current
        if data.get("messages") or data.get("status") != previous:
            self._append(sid, None, "safety", data)

    def _keep(self, sid: str, rid: int | None, kind: str, content: bytes) -> None:
        if not rid:
            return
        self._media.setdefault((sid, rid), {})[kind] = content
        while len(self._media) > MAX_MEDIA:
            self._media.popitem(last=False)

    # Giữ bản thu để nghe lại câu đầu vào khi đối chiếu ASR.
    def audio(self, sid: str, rid: int, pcm: bytes, image: bytes | None = None) -> None:
        if self.enabled:
            self._keep(sid, rid, "audio", prepare_audio(pcm))
            if image is not None:
                self._keep(sid, rid, "image", image)

    def latest_audio(self, sid: str, rid: int) -> bytes | None:
        return self._media.get((sid, rid), {}).get("audio")

    def safety_frame(self, sid: str) -> bytes | None:
        return self._safety_frames.get(sid)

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
        self._safety.pop(sid, None)
        self._safety_frames.pop(sid, None)
        for key in [key for key in self._media if key[0] == sid]:
            del self._media[key]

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
                "safety": self._safety.get(sid),
                "media": {
                    str(rid): {"image": "image" in saved, "audio": "audio" in saved}
                    for (owner, rid), saved in self._media.items()
                    if owner == sid
                },
            }
            for sid, state in self._active.items()
        }

    # Lấy ảnh mới nhất của phiên nếu có.
    def latest_frame(self, sid: str, rid: int | None = None) -> bytes | None:
        if rid is not None:
            return self._media.get((sid, rid), {}).get("image")
        return self._frames.get(sid, {}).get("jpeg")
