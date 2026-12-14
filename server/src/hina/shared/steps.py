# Chạy một bước xử lý: xếp hàng theo module, giới hạn thời gian và ghi vào nhật ký gỡ lỗi.
import asyncio
import time
from collections.abc import Callable

from hina.core.limits import ProcessingLimits
from hina.shared.pool import ModulePool

Note = Callable[..., None]


# Bỏ qua sự kiện khi không ghi nhật ký gỡ lỗi.
def noop(stage: str, **data: object) -> None:
    pass


# Tính thời gian đã trôi qua theo mili giây.
def elapsed_ms(start: float) -> int:
    return round((time.perf_counter() - start) * 1000)


class StepRunner:
    def __init__(self, limits: ProcessingLimits, pool: ModulePool) -> None:
        self._limits, self._pool = limits, pool

    async def run(
        self, fn, *, note: Note = noop, stage: str, input: object = None, timeout_s: float | None = None
    ):
        started = time.perf_counter()
        note(f"{stage}:start", input=input, status="running")
        try:
            async with self._pool.slot(stage):
                async with asyncio.timeout(
                    timeout_s if timeout_s is not None else self._limits.stage_timeout_s
                ):
                    result = await fn()
        except asyncio.CancelledError:
            note(stage, status="cancelled", ms=elapsed_ms(started))
            raise
        except Exception as error:
            failure = {"error": type(error).__name__, "message": str(error)}
            note(stage, status="failed", ms=elapsed_ms(started), **failure)
            raise
        note(
            stage,
            status="failed" if getattr(result, "error", None) else "completed",
            output=result,
            ms=elapsed_ms(started),
        )
        return result
