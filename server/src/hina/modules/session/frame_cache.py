import asyncio
import math
import time

from hina.core.limits import ProcessingLimits
from hina.shared.image import ImageFrame


class FrameCache:
    # Một phiên chỉ giữ khung mới nhất, không tích lũy ảnh trong hàng đợi.
    def __init__(self, limits: ProcessingLimits) -> None:
        self._limits = limits
        self._latest: tuple[bytes, float, float] | None = None
        self._changed = asyncio.Event()

    # Dùng thời gian thu nhận và đồng hồ đơn điệu để ảnh không trở nên mới do chỉnh giờ.
    def publish(self, image: bytes, captured_at: float) -> None:
        if not math.isfinite(captured_at) or captured_at > time.time():
            return
        self._latest = image, captured_at, time.monotonic()
        self._changed.set()

    # Chờ một ảnh đủ mới; giữ thời gian chụp để kết quả được kiểm tra hết hiệu lực.
    async def capture(self) -> ImageFrame | None:
        try:
            async with asyncio.timeout(self._limits.image_wait_timeout_s):
                while True:
                    self._changed.clear()
                    if self._latest is not None:
                        image, captured_at, received_at = self._latest
                        age = max(time.time() - captured_at, time.monotonic() - received_at)
                        if 0 <= age <= self._limits.image_max_age_s:
                            return ImageFrame(image, captured_at)
                    await self._changed.wait()
        except TimeoutError:
            return None

    # Xóa dữ liệu khi phiên đóng hoặc camera bị tắt.
    def clear(self) -> None:
        self._latest = None
        self._changed.set()
