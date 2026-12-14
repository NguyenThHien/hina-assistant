# Nhận khung hình: chuẩn hóa ảnh rồi phát cho phiên, cảnh báo và trang gỡ lỗi.
import asyncio
import struct

from hina.shared.image import CropError, prepare_image


class FrameIntake:
    def __init__(self, connection) -> None:
        self.connection = connection

    async def accept(self, rid, payload):
        connection, settings = self.connection, self.connection.c.settings
        if len(payload) < 9:
            await connection.error("INVALID_IMAGE", "Dữ liệu khung hình không hợp lệ.", rid)
            return
        captured_at = struct.unpack_from(">Q", payload)[0] / 1000
        try:
            image = await asyncio.to_thread(
                prepare_image, payload[8:], settings.image_max_side, settings.image_max_pixels
            )
        except CropError:
            await connection.error("INVALID_IMAGE", "Ảnh bị lỗi. Bạn giữ máy ổn định và chụp lại nhé.", rid)
            return
        if not connection.lifecycle.current():
            return
        connection.latest_image = image
        connection.lifecycle.captured_at = captured_at
        connection.lifecycle.image = image
        connection.frames.publish(image, captured_at)
        connection.safety.submit(image, captured_at)
        connection.c.debug.frame(connection.sid, image)
