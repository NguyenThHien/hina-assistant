import asyncio
import io
import time
from types import SimpleNamespace
from unittest.mock import AsyncMock

import httpx
from PIL import Image

from hina.core.limits import ProcessingLimits
from hina.modules.objects.api import DetectionApi
from hina.modules.session.service import ConnectionLifecycle


# Kiểm tra cảnh báo lúc mở phiên gửi ảnh đã thu nhỏ, giống vòng giám sát.
def test_activation_safety_check_sends_a_downscaled_image():
    buffer = io.BytesIO()
    Image.new("RGB", (1920, 1080)).save(buffer, "JPEG")
    detect = AsyncMock(return_value=[])
    session = SimpleNamespace(id="s1", connection_id="c1")
    settings = SimpleNamespace(
        safety_enabled=True,
        image_max_age_s=5,
        session_request_timeout_s=5,
        detector_timeout_s=5,
        safety_image_max_side=640,
    )
    container = SimpleNamespace(
        settings=settings,
        ai=SimpleNamespace(safety_detector=SimpleNamespace(detect=detect)),
        store=SimpleNamespace(get=lambda _: session),
    )
    lifecycle = ConnectionLifecycle(SimpleNamespace(c=container), session, "c1")
    lifecycle.image, lifecycle.captured_at = buffer.getvalue(), time.time()

    assert asyncio.run(lifecycle.check_safety()) is True
    assert max(Image.open(io.BytesIO(detect.await_args.args[0])).size) == 640


# Lần gọi đầu Roboflow khởi động chậm hơn hạn của một khung quét; không được coi là hỏng.
def test_activation_check_tolerates_a_slow_first_detector_call():
    async def slow(request):
        await asyncio.sleep(0.2)
        return httpx.Response(200, json={"image": {"width": 640, "height": 360}, "predictions": []})

    buffer = io.BytesIO()
    Image.new("RGB", (640, 360)).save(buffer, "JPEG")
    session = SimpleNamespace(id="s1", connection_id="c1")
    settings = SimpleNamespace(
        safety_enabled=True,
        image_max_age_s=5,
        session_request_timeout_s=15,
        detector_timeout_s=15,
        safety_image_max_side=640,
    )

    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(slow)) as http:
            detector = DetectionApi(
                http, "key", "https://example.com", timeout_s=0.05, limits=ProcessingLimits(_env_file=None)
            )
            container = SimpleNamespace(
                settings=settings,
                ai=SimpleNamespace(safety_detector=detector),
                store=SimpleNamespace(get=lambda _: session),
            )
            lifecycle = ConnectionLifecycle(SimpleNamespace(c=container), session, "c1")
            lifecycle.image, lifecycle.captured_at = buffer.getvalue(), time.time()
            return await lifecycle.check_safety()

    assert asyncio.run(run()) is True
