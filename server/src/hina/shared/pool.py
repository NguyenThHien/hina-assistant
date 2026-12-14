import asyncio
import heapq
import itertools
from contextlib import asynccontextmanager
from contextvars import ContextVar

from hina.core.limits import ProcessingLimits

request_order = ContextVar("request_order", default=0)


class QueueBusy(Exception):
    pass


class ModulePool:
    # Mỗi khối có giới hạn và hàng đợi riêng; các khối độc lập không chặn nhau.
    def __init__(self, limits: ProcessingLimits) -> None:
        self._limits = limits
        self._active: dict[str, int] = {}
        self._waiters: dict[str, list] = {}
        self._tickets = itertools.count()

    # Cấp chỗ theo thứ tự yêu cầu, thu hồi cả tác vụ hết hạn hoặc đã hủy.
    @asynccontextmanager
    async def slot(self, module: str):
        queue = self._waiters.setdefault(module, [])
        future = asyncio.get_running_loop().create_future()
        if self._active.get(module, 0) < self._limits.module_concurrency and not queue:
            self._active[module] = self._active.get(module, 0) + 1
            future.set_result(None)
        else:
            if len(queue) >= self._limits.queue_max_requests:
                raise QueueBusy("Hàng đợi xử lý đã đầy.")
            heapq.heappush(queue, (request_order.get(), next(self._tickets), future))
        acquired = False
        try:
            try:
                async with asyncio.timeout(self._limits.queue_wait_timeout_s):
                    await asyncio.shield(future)
                    acquired = True
            except TimeoutError:
                raise QueueBusy("Yêu cầu đã chờ xử lý quá lâu.") from None
            yield
        finally:
            if acquired or (future.done() and not future.cancelled()):
                self._active[module] -= 1
            else:
                future.cancel()
            queue[:] = [entry for entry in queue if not entry[2].cancelled()]
            heapq.heapify(queue)
            while queue and self._active.get(module, 0) < self._limits.module_concurrency:
                waiting = heapq.heappop(queue)[2]
                if not waiting.cancelled():
                    self._active[module] = self._active.get(module, 0) + 1
                    waiting.set_result(None)
