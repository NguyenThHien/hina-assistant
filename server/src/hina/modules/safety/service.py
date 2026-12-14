import asyncio
import io
import time

from PIL import Image, ImageStat

from hina.core.limits import ProcessingLimits
from hina.modules.safety.model import HazardTracker
from hina.shared.image import prepare_image

STATUS_MESSAGES = {
    "SAFETY_IMAGE_UNAVAILABLE": (
        "Hina tạm thời không nhận được hình ảnh để cảnh báo nguy hiểm. Bạn hãy thận trọng khi di chuyển."
    ),
    "SAFETY_DEGRADED": (
        "Khả năng cảnh báo nguy hiểm của Hina đang bị hạn chế. Bạn hãy thận trọng khi di chuyển."
    ),
    "SAFETY_UNAVAILABLE": (
        "Chức năng cảnh báo nguy hiểm của Hina đang tạm thời gián đoạn. "
        "Bạn không nên phụ thuộc vào cảnh báo của Hina khi di chuyển."
    ),
    "SAFETY_LOW_IMAGE_QUALITY": (
        "Hình ảnh camera chưa đủ rõ để cảnh báo. Bạn vui lòng điều chỉnh camera hoặc ánh sáng."
    ),
    "SAFETY_RESTORED": "Chức năng cảnh báo nguy hiểm của Hina đã hoạt động trở lại.",
}


class SafetyMonitor:
    # Safety có worker, bộ theo dõi và ACK riêng, không đi qua hàng đợi nghiệp vụ.
    def __init__(self, detector, emit, *, limits: ProcessingLimits | None = None, note=None):
        self._detector, self._emit, self._note = detector, emit, note
        self.limits = limits or ProcessingLimits()
        self.enabled = self.limits.safety_enabled
        self.tracker = HazardTracker(self.limits)
        self._latest = None
        self._wake = asyncio.Event()
        self._last_image = time.monotonic()
        self._bad_since = {}
        self._status_code = None
        self._healthy_since = None
        self._pending = {}
        self._generation = 0
        self._retry_tasks = set()
        self._arrivals = []

    @property
    def interrupted(self) -> bool:
        return self._status_code not in {None, "SAFETY_RESTORED"}

    # Chỉ giữ khung mới nhất có thời gian thu nhận, bỏ ảnh cũ ngay khi tiếp nhận.
    def submit(self, image: bytes, captured_at: float):
        if not self.enabled:
            return
        age = time.time() - captured_at
        if not 0 <= age <= self.limits.safety_frame_max_age_s:
            self._trace("skipped", self._too_old(age), image=image)
            return
        self._latest = image, captured_at
        self._last_image = time.monotonic()
        self._arrivals.append(self._last_image)
        self._arrivals = [
            stamp
            for stamp in self._arrivals
            if self._last_image - stamp <= self.limits.safety_degraded_after_s
        ]
        self._wake.set()

    # Người dùng tắt chức năng phải hủy cả theo dõi và cảnh báo đang chờ phát.
    async def set_enabled(self, enabled: bool):
        self.enabled = enabled and self.limits.safety_enabled
        self._generation += 1
        self._latest = None
        self._pending.clear()
        for event in self.tracker.reset():
            await self._emit(event)
        self._bad_since.clear()
        self._arrivals.clear()
        for task in self._retry_tasks:
            task.cancel()
        self._last_image = time.monotonic()
        self._wake.set()

    # ACK mọi trạng thái hợp lệ để cảnh báo trùng hoặc hết hạn không bị gửi lại.
    def acknowledge(self, alert_id: str):
        self._pending.pop(alert_id, None)

    # Chỉ gọi API với ảnh còn mới; một API chậm không tích lũy hàng đợi camera.
    async def run(self):
        while True:
            if not self.enabled:
                await self._wake.wait()
                self._wake.clear()
                continue
            try:
                async with asyncio.timeout(1 / self.limits.safety_target_fps):
                    await self._wake.wait()
            except TimeoutError:
                pass
            self._wake.clear()
            await self._retry_alerts()
            now = time.monotonic()
            if now - self._last_image > self.limits.safety_unavailable_after_s:
                self._trace("skipped", "Không nhận được ảnh mới từ App")
                await self._status("SAFETY_IMAGE_UNAVAILABLE")
                continue
            frame, self._latest = self._latest, None
            if frame is None:
                continue
            image, captured_at = frame
            age = time.time() - captured_at
            if not 0 <= age <= self.limits.safety_frame_max_age_s:
                self._trace("skipped", self._too_old(age), image=image)
                continue
            try:
                generation = self._generation
                started = time.monotonic()
                async with asyncio.timeout(self.limits.safety_frame_timeout_s):
                    quality = await asyncio.to_thread(self._quality, image)
                    if quality:
                        self._trace("skipped", "Ảnh quá tối hoặc quá sáng", image=image)
                        await self._bad("SAFETY_LOW_IMAGE_QUALITY", self.limits.safety_unavailable_after_s)
                        continue
                    self._bad_since.pop("SAFETY_LOW_IMAGE_QUALITY", None)
                    small = await asyncio.to_thread(prepare_image, image, self.limits.safety_image_max_side)
                    detections = await self._detector.detect(small)
                if not self.enabled or generation != self._generation:
                    continue
                age = time.time() - captured_at
                if age > self.limits.safety_frame_max_age_s:
                    self._trace("skipped", f"Có kết quả quá muộn. {self._too_old(age)}", image=image)
                    await self._bad("SAFETY_DEGRADED", self.limits.safety_degraded_after_s)
                    continue
                elapsed = time.monotonic() - started
                span = self._arrivals[-1] - self._arrivals[0] if len(self._arrivals) > 1 else 0
                rate = (len(self._arrivals) - 1) / span if span else self.limits.safety_target_fps
                if elapsed > 1 / self.limits.safety_target_fps or rate < self.limits.safety_target_fps * 0.95:
                    await self._bad("SAFETY_DEGRADED", self.limits.safety_degraded_after_s)
                else:
                    self._bad_since.pop("SAFETY_DEGRADED", None)
                    await self._healthy()
                messages = self.tracker.update(detections, time.monotonic(), time.time())
                for message in messages:
                    if message["type"] == "alert":
                        self._pending[message["alert_id"]] = (message, time.monotonic(), False)
                        task = asyncio.create_task(self._retry_after_ack_deadline())
                        self._retry_tasks.add(task)
                        task.add_done_callback(self._retry_tasks.discard)
                    await self._emit(message)
                self._trace(
                    "completed",
                    "" if detections else "Bộ phát hiện không thấy vật nào",
                    image=image,
                    ms=round(elapsed * 1000),
                    detections=self.tracker.report,
                    messages=messages,
                )
            except asyncio.CancelledError:
                raise
            except Exception as error:
                self._trace("failed", f"{type(error).__name__}: {error}", image=image)
                if self.enabled and generation == self._generation:
                    await self._bad("SAFETY_UNAVAILABLE", self.limits.safety_unavailable_after_s)

    def _too_old(self, age: float) -> str:
        return f"Ảnh đã {age:.1f} s, giới hạn {self.limits.safety_frame_max_age_s:g} s"

    def _trace(self, status, reason, *, image=None, ms=None, detections=(), messages=()):
        if self._note:
            self._note(
                "safety",
                status=status,
                reason=reason,
                image=image,
                ms=ms,
                detections=list(detections),
                messages=list(messages),
            )

    # Bộ đếm ACK riêng không bị chậm theo chu kỳ xử lý camera.
    async def _retry_after_ack_deadline(self):
        await asyncio.sleep(self.limits.safety_ack_timeout_s)
        try:
            await self._retry_alerts()
        except Exception:
            # Kết nối có thể đã đóng; worker WebSocket chịu trách nhiệm khôi phục.
            pass

    # Thu hồi bộ đếm gửi lại để không phát cảnh báo sau khi phiên đã đóng.
    async def close(self):
        self.enabled = False
        self._generation += 1
        tasks = list(self._retry_tasks)
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        self._pending.clear()
        self.tracker.reset()

    # Nhận biết ảnh quá tối hoặc quá sáng, không suy diễn nguyên nhân bị che camera.
    def _quality(self, image: bytes) -> bool:
        with Image.open(io.BytesIO(image)) as source:
            source.thumbnail((64, 64))
            luminance = ImageStat.Stat(source.convert("L")).mean[0]
        return luminance < self.limits.safety_min_luma or luminance > self.limits.safety_max_luma

    # Gộp lỗi liên tục thành một thông báo trạng thái, không phát lại mỗi khung lỗi.
    async def _bad(self, code, delay):
        self._healthy_since = None
        started = self._bad_since.setdefault(code, time.monotonic())
        if time.monotonic() - started >= delay:
            await self._status(code)

    # Chỉ báo khôi phục sau khoảng hoạt động ổn định đã cấu hình.
    async def _healthy(self):
        if self._bad_since:
            return
        now = time.monotonic()
        if self._healthy_since is None:
            self._healthy_since = now
        if self._status_code and now - self._healthy_since >= self.limits.safety_restore_after_s:
            await self._status("SAFETY_RESTORED")

    # Thông báo mất ảnh không làm người dùng hiểu rằng môi trường đã an toàn.
    async def _status(self, code):
        if code == self._status_code:
            return
        self._status_code = code
        if code != "SAFETY_RESTORED":
            self._healthy_since = None
        await self._emit(
            {"type": code, "available": code == "SAFETY_RESTORED", "message": STATUS_MESSAGES[code]}
        )

    # Gửi lại tối đa một lần với cùng alert_id nếu nguy cơ và thời hạn còn hợp lệ.
    async def _retry_alerts(self):
        now, wall_time = time.monotonic(), time.time()
        for alert_id, (event, sent_at, retried) in list(self._pending.items()):
            tracks = [self.tracker.tracks.get(track_id) for track_id in event["track_ids"]]
            if event["expires_at"] <= wall_time or not any(
                track is not None
                and track.absent_since is None
                and track.risk_level == event["risk_level"]
                and self.tracker.position(track.detection.box) == event["position"]
                for track in tracks
            ):
                self._pending.pop(alert_id, None)
                continue
            if not retried and now - sent_at >= self.limits.safety_ack_timeout_s:
                self._pending[alert_id] = event, sent_at, True
                await self._emit(event)
