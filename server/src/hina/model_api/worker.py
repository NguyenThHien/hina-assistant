# Một tiến trình mỗi dịch vụ: hủy request sẽ dừng cả inference CPU/CUDA.

import asyncio
import logging
import multiprocessing
from contextlib import suppress

from fastapi import HTTPException

from hina.model_api.settings import ModelSettings

log = logging.getLogger(__name__)


# Nạp mô hình trong tiến trình con rồi xử lý tuần tự các payload đã kiểm tra.
def serve(connection, settings):
    from hina.model_api.runtime import PretrainedModel

    try:
        model = PretrainedModel(settings)
        while True:
            payload = connection.recv()
            try:
                result = None if payload.get("warmup") else model.infer(payload)
                connection.send((True, result))
            except Exception:
                log.exception("Mô hình pretrained xử lý không thành công.")
                connection.send((False, None))
    except Exception:
        log.exception("Không khởi động được tiến trình mô hình.")
    finally:
        connection.close()


# Nạp model một lần; dừng tiến trình suy luận khi yêu cầu bị hủy.
class ModelWorker:
    # Khởi tạo trạng thái nhẹ, chưa import framework hay tải trọng số.
    def __init__(self, settings: ModelSettings):
        self.settings = settings
        self._process = None
        self._connection = None
        self._loaded = False
        self._lock = asyncio.Lock()

    # Báo sẵn sàng khi tiến trình còn sống và đã nạp xong model.
    @property
    def ready(self):
        return bool(self._loaded and self._process and self._process.is_alive())

    # Dừng tiến trình trong hạn chờ và đóng kết nối nội bộ.
    def close(self):
        self._loaded = False
        if self._process is not None:
            if self._process.is_alive():
                self._process.terminate()
                self._process.join(timeout=2)
                if self._process.is_alive():
                    self._process.kill()
                    self._process.join(timeout=2)
            self._process.close()
            self._process = None
        if self._connection is not None:
            self._connection.close()
            self._connection = None

    # Chỉ chạy một yêu cầu; dừng suy luận khi quá hạn hoặc mất kết nối.
    async def run(self, payload, request):
        if self._lock.locked():
            raise HTTPException(429, "Mô hình đang bận, bạn thử lại sau nhé.")
        async with self._lock:
            sending = None
            try:
                if not self._process or not self._process.is_alive():
                    self.close()
                    context = multiprocessing.get_context("spawn")
                    self._connection, child = context.Pipe()
                    self._process = context.Process(target=serve, args=(child, self.settings), daemon=True)
                    self._process.start()
                    child.close()
                async with asyncio.timeout(self.settings.inference_timeout_s):
                    # Gửi dữ liệu ở luồng riêng để không chặn lúc nạp trọng số.
                    sending = asyncio.create_task(asyncio.to_thread(self._connection.send, payload))
                    while not sending.done() or not self._connection.poll():
                        if sending.done():
                            sending.result()
                        if not self._process.is_alive():
                            raise RuntimeError("Tiến trình mô hình đã dừng.")
                        if await request.is_disconnected():
                            raise HTTPException(499, "Thiết bị đã ngắt kết nối.")
                        await asyncio.sleep(0.05)
                    await sending
                    ok, result = self._connection.recv()
                if not ok:
                    raise RuntimeError("Mô hình xử lý không thành công.")
                self._loaded = True
                return result
            except BaseException:
                # Dừng cả tiến trình mô hình khi yêu cầu bị hủy.
                with suppress(Exception):
                    self.close()
                if sending is not None:
                    sending.cancel()
                    with suppress(BaseException):
                        await sending
                raise
