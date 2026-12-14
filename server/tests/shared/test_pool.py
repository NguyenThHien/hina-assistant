import asyncio

from hina.core.limits import ProcessingLimits
from hina.shared.pool import ModulePool, request_order


# Khối khác vẫn chạy khi ASR bận; yêu cầu ASR đến trước được cấp chỗ trước.
def test_independent_modules_order_and_cancellation():
    async def run():
        pool = ModulePool(ProcessingLimits(_env_file=None))
        entered, release = asyncio.Event(), asyncio.Event()
        order = []

        # Giữ chỗ của yêu cầu đầu để tạo hàng đợi xác định.
        async def first():
            async with pool.slot("asr"):
                entered.set()
                await release.wait()

        # Đặt thứ tự trong ngữ cảnh của từng yêu cầu, không dùng biến toàn cục.
        async def queued(name, seq, module="asr"):
            token = request_order.set(seq)
            try:
                async with pool.slot(module):
                    order.append(name)
            finally:
                request_order.reset(token)

        one = asyncio.create_task(first())
        await entered.wait()
        two = asyncio.create_task(queued("later", 3))
        three = asyncio.create_task(queued("earlier", 2))
        cancelled = asyncio.create_task(queued("cancelled", 1))
        await asyncio.sleep(0)
        cancelled.cancel()
        await asyncio.gather(cancelled, return_exceptions=True)
        await queued("ocr", 4, "ocr")
        assert order == ["ocr"]
        release.set()
        await asyncio.gather(one, two, three)
        assert order == ["ocr", "earlier", "later"]

    asyncio.run(run())
