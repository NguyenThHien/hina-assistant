import asyncio
import io
import time
from types import SimpleNamespace
from unittest.mock import AsyncMock

from PIL import Image

from hina.core.limits import ProcessingLimits
from hina.modules.objects.api import Detection
from hina.modules.safety.model import HazardTracker
from hina.modules.safety.service import SafetyMonitor


# Các prediction trùng vùng không được tạo nhiều nguy cơ giả.
def test_duplicate_detection_does_not_create_multiple_hazards():
    limits = ProcessingLimits(_env_file=None)
    tracker = HazardTracker(limits)
    item = Detection("person", (0.1, 0.1, 0.9, 0.9), 0.95)
    events = tracker.update([item, item], 1, 100)
    assert len(tracker.tracks) == 1
    assert len(events) == 1 and events[0]["track_ids"] == ["1"]


# Ảnh cũ không được gửi API, kể cả khi nội dung ảnh giải mã được.
def test_stale_frame_never_calls_provider():
    async def run():
        detect = AsyncMock(return_value=[])
        monitor = SafetyMonitor(
            SimpleNamespace(detect=detect),
            AsyncMock(),
            limits=ProcessingLimits(_env_file=None, safety_enabled=True),
        )
        monitor.submit(b"image", time.time() - 3)
        assert monitor._latest is None
        detect.assert_not_called()
        await monitor.close()

    asyncio.run(run())


# Cảnh báo gửi lại đúng một lần cùng mã; ACK hoặc tắt chức năng chấm dứt chờ.
def test_alert_retry_and_shutdown():
    async def run():
        image = io.BytesIO()
        Image.new("RGB", (100, 100), (120, 120, 120)).save(image, format="JPEG")
        events, received = [], asyncio.Event()

        async def emit(event):
            events.append(event)
            if sum(item["type"] == "alert" for item in events) == 2:
                received.set()

        limits = ProcessingLimits(_env_file=None, safety_enabled=True, safety_ack_timeout_s=0.01)
        detector = SimpleNamespace(
            detect=AsyncMock(return_value=[Detection("person", (0.1, 0.1, 0.9, 0.9), 0.95)])
        )
        monitor = SafetyMonitor(detector, emit, limits=limits)
        worker = asyncio.create_task(monitor.run())
        try:
            monitor.submit(image.getvalue(), time.time())
            await asyncio.wait_for(received.wait(), 1)
            alerts = [item for item in events if item["type"] == "alert"]
            assert len(alerts) == 2 and alerts[0]["alert_id"] == alerts[1]["alert_id"]
            monitor.acknowledge(alerts[0]["alert_id"])
            await monitor.set_enabled(False)
            assert monitor._pending == {} and monitor.tracker.tracks == {}
        finally:
            worker.cancel()
            await asyncio.gather(worker, return_exceptions=True)
            await monitor.close()

    asyncio.run(run())


def run_one_frame(detect):
    async def run():
        image = io.BytesIO()
        Image.new("RGB", (100, 100), (120, 120, 120)).save(image, format="JPEG")
        events = []
        monitor = SafetyMonitor(
            SimpleNamespace(detect=detect),
            AsyncMock(side_effect=events.append),
            # conftest ép biến môi trường; ở đây cần đúng hạn mặc định của sản phẩm.
            limits=ProcessingLimits(
                _env_file=None,
                safety_enabled=True,
                safety_unavailable_after_s=1.2,
                safety_frame_timeout_s=ProcessingLimits.model_fields["safety_frame_timeout_s"].default,
            ),
        )
        worker = asyncio.create_task(monitor.run())
        try:
            for _ in range(3):
                monitor.submit(image.getvalue(), time.time())
                await asyncio.sleep(0.9)
            return [event["type"] for event in events]
        finally:
            worker.cancel()
            await asyncio.gather(worker, return_exceptions=True)
            await monitor.close()

    return asyncio.run(run())


# API cảnh báo trên mạng mất cỡ nửa giây vẫn phải tạo được cảnh báo.
def test_network_latency_still_produces_an_alert():
    async def detect(_image):
        await asyncio.sleep(0.6)
        return [Detection("person", (0.1, 0.1, 0.9, 0.9), 0.95)]

    assert "alert" in run_one_frame(detect)


# Vật chỉ được đoán mơ hồ thì bỏ qua, không phải lỗi của chức năng cảnh báo.
def test_low_confidence_objects_do_not_report_an_outage():
    async def detect(_image):
        return [Detection("person", (0.1, 0.1, 0.9, 0.9), 0.2)]

    assert "SAFETY_UNAVAILABLE" not in run_one_frame(detect)


# Ảnh cảnh báo được thu nhỏ trước khi gửi để kịp nhịp quét; trang gỡ lỗi vẫn thấy ảnh gốc.
def test_safety_frames_are_downscaled_before_detection():
    async def run():
        original = io.BytesIO()
        Image.new("RGB", (1280, 960), (120, 120, 120)).save(original, format="JPEG")
        detect = AsyncMock(return_value=[])
        notes = []
        monitor = SafetyMonitor(
            SimpleNamespace(detect=detect),
            AsyncMock(),
            limits=ProcessingLimits(_env_file=None, safety_enabled=True),
            note=lambda stage, **data: notes.append(data),
        )
        worker = asyncio.create_task(monitor.run())
        try:
            monitor.submit(original.getvalue(), time.time())
            await asyncio.sleep(0.3)
        finally:
            worker.cancel()
            await asyncio.gather(worker, return_exceptions=True)
            await monitor.close()
        with Image.open(io.BytesIO(detect.await_args.args[0])) as sent:
            assert sent.size == (640, 480)
        assert notes[-1]["image"] == original.getvalue()

    asyncio.run(run())
