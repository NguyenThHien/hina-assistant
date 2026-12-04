import asyncio
import logging
import time
from collections.abc import Awaitable, Callable

from hina.ai.base import Detector
from hina.safety.risk import assess

log = logging.getLogger(__name__)


# Chạy độc lập với luồng hỏi đáp: mỗi kết nối 1 task, luôn xử lý frame mới nhất.
class SafetyMonitor:
    # Khởi tạo theo dõi ảnh mới và các đợt cảnh báo vật cản.
    def __init__(
        self,
        detector: Detector,
        emit: Callable[[dict], Awaitable[None]],
        *,
        frame_timeout_s: float = 5,
        clear_frames: int = 3,
        min_confidence: float = 0.35,
        note: Callable[..., None] | None = None,
    ) -> None:
        self._detector = detector
        self._emit = emit
        self._latest: bytes | None = None
        self._wake = asyncio.Event()
        self._frame_timeout_s = frame_timeout_s
        self._clear_frames = clear_frames
        self._healthy = True
        self._last_key: tuple | None = None
        self._clear_count = 0
        self._event_counter = 0
        self._min_confidence = min_confidence
        self._note = note

    # Thay ảnh đang chờ bằng ảnh mới nhất.
    def submit(self, frame: bytes) -> None:
        self._latest = frame  # ghi đè = bỏ frame cũ chưa kịp xử lý
        self._wake.set()

    # Theo dõi vật cản và báo khi camera hoặc mô hình gián đoạn.
    async def run(self) -> None:
        while True:
            try:
                async with asyncio.timeout(self._frame_timeout_s):
                    await self._wake.wait()
            except TimeoutError:
                await self._status(False)
                continue
            self._wake.clear()
            frame, self._latest = self._latest, None
            if frame is None:
                continue
            try:
                started = time.monotonic()
                if self._note:
                    self._note("safety:start", status="running", input={"image_bytes": len(frame)})
                async with asyncio.timeout(self._frame_timeout_s):
                    alert = await self._assess(frame)
                if time.monotonic() - started > self._frame_timeout_s:
                    await self._status(False)
                    continue
            except Exception as error:
                log.warning("Không thể đánh giá vật cản lúc này.")
                if self._note:
                    self._note(
                        "safety",
                        status="failed",
                        error=type(error).__name__,
                        ms=round((time.monotonic() - started) * 1000),
                    )
                await self._status(False)
                continue
            await self._status(True)
            if alert:
                self._clear_count = 0
                key = (alert["level"], alert["label"], alert["direction"])
                if key != self._last_key:
                    self._event_counter += 1
                    self._last_key = key
                    await self._emit(alert | {"event_id": str(self._event_counter)})
            else:
                self._clear_count += 1
                if self._last_key is not None and self._clear_count >= self._clear_frames:
                    self._last_key = None
                    await self._emit({"type": "alert_clear"})

    # Gửi trạng thái khi khả năng quét vật cản thay đổi.
    async def _status(self, available: bool) -> None:
        if self._healthy == available:
            return
        self._healthy = available
        message = (
            "Đã khôi phục quét vật cản."
            if available
            else "Quét vật cản đang gián đoạn. Bạn không nên dựa vào cảnh báo lúc này."
        )
        await self._emit({"type": "safety_status", "available": available, "message": message})

    # Phát hiện vật cản và đánh giá mức nguy hiểm.
    async def _assess(self, frame: bytes) -> dict | None:
        started = time.monotonic()
        dets = await self._detector.detect(frame)
        hazards = [d for d in dets if d.confidence >= self._min_confidence]
        alert = assess(hazards)
        if self._note:
            self._note(
                "safety",
                status="completed",
                output={"detections": dets, "alert": alert},
                ms=round((time.monotonic() - started) * 1000),
            )
        return alert
