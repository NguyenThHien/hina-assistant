import asyncio
import time

from hina.core.limits import ProcessingLimits
from hina.modules.session.frame_cache import FrameCache


# Không dùng ảnh cũ, nhưng nhận được ảnh mới trong khi nghiệp vụ đang chờ.
def test_frame_wait_uses_new_capture_and_discards_stale():
    async def run():
        cache = FrameCache(ProcessingLimits(_env_file=None, image_wait_timeout_s=0.05))
        cache.publish(b"old", time.time() - 2)
        task = asyncio.create_task(cache.capture())
        await asyncio.sleep(0)
        assert not task.done()
        cache.publish(b"new", time.time())
        assert (await task).image == b"new"

    asyncio.run(run())


# Mất camera kết thúc chờ đúng hạn, không trả khung cũ hay khung từ tương lai.
def test_missing_or_future_image_returns_none():
    async def run():
        cache = FrameCache(ProcessingLimits(_env_file=None, image_wait_timeout_s=0.01))
        cache.publish(b"future", time.time() + 10)
        assert await cache.capture() is None

    asyncio.run(run())
