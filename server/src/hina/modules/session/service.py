import asyncio
import base64
import binascii
import time

from hina.modules.session.model import ACTIVE, WAITING_ACTIVATION
from hina.shared.audio import validate_audio
from hina.shared.image import prepare_image


class ConnectionLifecycle:
    # Mỗi kết nối có bộ kiểm tra riêng và không dùng ảnh từ kết nối trước.
    def __init__(self, connection, session, connection_id):
        self.connection = connection
        self.session = session
        self.connection_id = connection_id
        self.captured_at = None
        self.image = None

    # Kiểm tra quyền sở hữu trước và sau mọi thao tác bất đồng bộ.
    def current(self):
        session = self.connection.c.store.get(self.session.id)
        return session is self.session and session.connection_id == self.connection_id

    # Trạng thái Safety phải phản ánh cả lỗi giám sát phát sinh trong phiên.
    def status(self, kind):
        connection, session = self.connection, self.session
        age = max(0, (time.time() - self.captured_at) * 1000) if self.captured_at is not None else None
        available = session.safety_available and connection.safety.enabled
        if connection.safety.interrupted:
            available = False
        return {
            "type": kind,
            "session_id": session.id,
            "connection_id": self.connection_id,
            "server_time_ms": int(time.time() * 1000),
            "state": session.state,
            "safety_enabled": session.config["safety_enabled"],
            "safety_available": available,
            "frame_delay_ms": age,
        }

    # Gọi detector thực trong thời gian hữu hạn, không dùng việc có khóa để báo khỏe.
    async def check_safety(self):
        connection = self.connection
        if not connection.c.settings.safety_enabled or self.image is None or self.captured_at is None:
            return False
        if not 0 <= time.time() - self.captured_at <= connection.c.settings.image_max_age_s:
            return False
        # Lần gọi đầu có thể mất hơn 3s (dịch vụ khởi động nguội) nên không dùng hạn của khung quét.
        # Chừa 3s để App, vốn chờ session_request_timeout_s, vẫn nhận được câu trả lời.
        limit = min(
            connection.c.settings.session_request_timeout_s - 3, connection.c.settings.detector_timeout_s
        )
        try:
            async with asyncio.timeout(limit):
                small = await asyncio.to_thread(
                    prepare_image, self.image, connection.c.settings.safety_image_max_side
                )
                await connection.c.ai.safety_detector.detect(small, timeout_s=limit)
            return self.current()
        except Exception:
            return False

    # Chỉ kiểm tra dữ liệu thiết bị; độ sáng được xử lý riêng trong từng chức năng.
    def validation_error(self, data):
        connection = self.connection
        if self.session.state != WAITING_ACTIVATION:
            return "INVALID_STATE", "Phiên chưa sẵn sàng để kích hoạt. Vui lòng bắt đầu phiên mới."
        try:
            encoded = data.get("audio")
            if not isinstance(encoded, str) or len(encoded) > connection.c.settings.max_frame_bytes * 2:
                raise ValueError
            audio = base64.b64decode(encoded, validate=True)
            validate_audio(audio, connection.c.settings.max_audio_seconds)
            if audio[:4] == b"RIFF" or len(audio) < connection.c.settings.session_validation_audio_min_bytes:
                raise ValueError
        except (ValueError, binascii.Error):
            return "INVALID_AUDIO", "Server chưa nhận được mẫu micro hợp lệ. Vui lòng bấm Kiểm tra lại."
        if self.image is None or self.captured_at is None:
            return "IMAGE_MISSING", "Server chưa nhận được ảnh camera hợp lệ. Vui lòng bấm Kiểm tra lại."
        age = time.time() - self.captured_at
        if age < 0:
            return (
                "IMAGE_CLOCK_MISMATCH",
                "Thời gian ảnh đi trước server. Vui lòng bật ngày giờ tự động trên điện thoại và máy chủ.",
            )
        if age > connection.c.settings.image_max_age_s:
            return "IMAGE_STALE", "Ảnh đến server quá trễ. Vui lòng kiểm tra kết nối và bấm Kiểm tra lại."
        return None

    # Chỉ kích hoạt sau ảnh đã giải mã, có thời gian mới và PCM16 đủ độ dài.
    async def activate(self, data):
        connection, session = self.connection, self.session
        if not self.current() or data.get("connection_id") != self.connection_id:
            await connection.error("INVALID_CONNECTION", "Kết nối không còn hiệu lực.")
            return
        if session.state == ACTIVE:
            await connection.out.json(self.status("SESSION_ACTIVE"))
            return
        failure = self.validation_error(data)
        if failure:
            await connection.out.json(
                {
                    "type": "SESSION_TEST_FAILED",
                    "connection_id": self.connection_id,
                    "code": failure[0],
                    "message": failure[1],
                }
            )
            return
        available = await self.check_safety() if session.config["safety_enabled"] else False
        if not self.current():
            return
        session.safety_available = available
        session.state = ACTIVE
        await connection.safety.set_enabled(available and session.config["safety_enabled"])
        await connection.out.json(self.status("SESSION_ACTIVE"))

    # Bật Safety chỉ sau khi detector đã kiểm tra ảnh mới của kết nối hiện tại.
    async def set_safety(self, enabled):
        connection, session = self.connection, self.session
        available = await self.check_safety() if enabled else False
        if not self.current():
            return
        session.config["safety_enabled"] = enabled
        session.safety_available = available
        await connection.safety.set_enabled(enabled and available)
        await connection.out.json(self.status("SESSION_STATUS"))

    # Thử lại dịch vụ đã lỗi bằng ảnh mới khi heartbeat tới, bỏ qua nếu người dùng tắt.
    async def refresh_safety(self):
        connection, session = self.connection, self.session
        if session.state != ACTIVE or not session.config["safety_enabled"]:
            return
        if connection.safety.enabled:
            return
        available = await self.check_safety()
        if not self.current():
            return
        session.safety_available = available
        if available:
            await connection.safety.set_enabled(True)
