import asyncio
import base64
import io
import struct
import time
from dataclasses import replace
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest
from conftest import activate_session
from PIL import Image

from hina.modules.session.controller import ws_endpoint
from hina.modules.session.model import InMemoryStore
from hina.modules.session.protocol import Kind, encode_frame


# Gửi lại cùng mã không được tạo phiên trùng hoặc đổi cấu hình.
def test_create_idempotency_and_conflict(client):
    body = {"request_id": "create-one", "config": {"safety_enabled": False}}
    first = client.post("/sessions", json=body)
    again = client.post("/sessions", json=body)
    assert first.status_code == again.status_code == 201
    assert first.json() == again.json()
    assert first.json()["state"] == "WAITING_CONNECTION"
    body["config"]["safety_enabled"] = True
    assert client.post("/sessions", json=body).status_code == 409


# Trước phiên chưa có ảnh: vẫn cho tạo phiên và không kết luận gì về cảnh báo.
def test_readiness_without_safety_does_not_block(client):
    body = client.get("/readiness?safety_enabled=true").json()
    assert body["ready"] is True
    assert body["accepting_sessions"] is True
    assert "safety_available" not in body
    assert "client_policy" in body


# Không gán tài nguyên socket cũ nếu phiên đổi trong lúc chờ dọn dẹp hoặc accept.
@pytest.mark.parametrize("stage", ["cleanup", "accept"])
@pytest.mark.parametrize("change", ["replace", "end"])
def test_socket_loses_ownership_during_handshake(client, session, monkeypatch, stage, change):
    store = client.app.state.container.store
    stored = store.get(session["id"])

    async def change_owner():
        if change == "end":
            store.delete(stored.id)
        else:
            store.connect(stored.id)

    old = SimpleNamespace(close=AsyncMock(side_effect=change_owner if stage == "cleanup" else None))
    stored.resource = old
    socket = SimpleNamespace(
        app=client.app,
        headers={"authorization": session["headers"]["Authorization"]},
        accept=AsyncMock(side_effect=change_owner if stage == "accept" else None),
        close=AsyncMock(),
    )

    def reject_stale_connection(*args):
        raise AssertionError("Không được cấp tài nguyên cho kết nối đã mất quyền sở hữu.")

    monkeypatch.setattr("hina.modules.session.controller.SessionConnection", reject_stale_connection)
    asyncio.run(ws_endpoint(socket))
    socket.close.assert_awaited_once_with(code=1008)


# Audio bật cảnh báo chỉ nhận dạng xác nhận, không tạo tác vụ NLU/nghiệp vụ.
@pytest.mark.parametrize("spoken,expected", [("có", "YES"), ("không", "NO"), ("chưa rõ", "UNKNOWN")])
def test_safety_choice_audio_has_own_control_id(client, session, spoken, expected):
    c = client.app.state.container
    recognize = AsyncMock(return_value=spoken)
    c.pipeline.transcribe_confirmation = recognize
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        activate_session(socket)
        socket.send_json({"type": "request_context", "request_id": 10, "purpose": "SAFETY_ENABLE"})
        socket.send_bytes(encode_frame(Kind.AUDIO, 10, b"\x01\x00" * 160))
        assert socket.receive_json() == {"type": "AUDIO_RECEIVED", "request_id": 10}
        result = socket.receive_json()
        if result["type"] == "SESSION_STATUS":
            result = socket.receive_json()
        assert result["type"] == "SAFETY_CHOICE_RESULT"
        assert result["request_id"] == 10 and result["choice"] == expected
        assert c.store.get(session["id"]).resource.requests.requests == {}
    recognize.assert_awaited_once()


# Chặn nghiệp vụ cho tới khi có ảnh mới và PCM hợp lệ.
def test_activation_gate_and_status(client, session):
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        connected = socket.receive_json()
        assert connected["state"] == "WAITING_ACTIVATION"
        assert abs(connected["server_time_ms"] - time.time() * 1000) < 1000
        socket.send_bytes(encode_frame(Kind.AUDIO, 1, b"\x01\x00"))
        assert socket.receive_json()["code"] == "SESSION_NOT_ACTIVE"
        socket.send_json(
            {"type": "SESSION_READY", "connection_id": connected["connection_id"], "audio": "bad!"}
        )
        assert socket.receive_json()["type"] == "SESSION_TEST_FAILED"
        socket.send_json({"type": "ping"})
        assert socket.receive_json()["state"] == "WAITING_ACTIVATION"


# Mất socket giữ phiên; nối lại cấp mã mới và cần dữ liệu mới.
def test_reconnect_same_session_and_delete(client, session):
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        old = activate_session(socket)
        socket.send_json({"type": "ping"})
        pong = socket.receive_json()
        assert pong["type"] == "pong" and pong["state"] == "ACTIVE"
        assert pong["frame_delay_ms"] >= 0
    status = client.get("/sessions/" + session["id"], headers=session["headers"]).json()
    assert status["state"] == "INTERRUPTED"
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        new = activate_session(socket)
        assert new["connection_id"] != old["connection_id"]
        assert client.delete("/sessions/" + session["id"], headers=session["headers"]).status_code == 204
    assert client.get("/sessions/" + session["id"], headers=session["headers"]).status_code == 410


# Đồng hồ giả kiểm tra chính xác TTL và bảo vệ kết nối cũ.
def test_store_expiry_and_old_connection_guard(monkeypatch):
    now = [1000.0]
    monkeypatch.setattr("hina.modules.session.model.time.time", lambda: now[0])
    store = InMemoryStore(reconnect_ttl_s=180)
    session = store.create("request", {"safety_enabled": False})
    old = store.connect(session.id)
    new = store.connect(session.id)
    store.interrupt(session.id, old)
    assert session.state == "WAITING_ACTIVATION"
    store.interrupt(session.id, new)
    now[0] += 181
    assert store.get(session.id) is None
    assert session.state == "EXPIRED"
    assert session.ended.is_set()


# Bật Safety thực sự gọi detector; lỗi API không chặn các chức năng khác.
@pytest.mark.parametrize("available", [True, False])
def test_activation_checks_real_detector(client, session, available):
    c = client.app.state.container
    detector = AsyncMock(return_value=[]) if available else AsyncMock(side_effect=RuntimeError("provider"))
    c.settings.safety_enabled = True
    c.store.get(session["id"]).config["safety_enabled"] = True
    client.app.state.container = replace(
        c, ai=replace(c.ai, safety_detector=SimpleNamespace(detect=detector))
    )
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        activate_session(socket)
        socket.send_json({"type": "ping"})
        status = socket.receive_json()
        assert status["state"] == "ACTIVE"
        assert status["safety_available"] is available
        assert detector.await_count >= 1


# Kết nối mới thay kết nối cũ ngay cả khi socket cũ chưa đóng.
def test_new_socket_replaces_old_without_interrupting_new(client, session):
    with client.websocket_connect("/ws", headers=session["headers"]) as old:
        activate_session(old)
        with client.websocket_connect("/ws", headers=session["headers"]) as new:
            activate_session(new)
            new.send_json({"type": "ping"})
            assert new.receive_json()["state"] == "ACTIVE"


# Đổi cấu hình trong phiên không làm mất tính lặp an toàn của mã tạo phiên.
def test_create_idempotency_uses_original_configuration(client):
    body = {"request_id": "immutable-create", "config": {"safety_enabled": False}}
    first = client.post("/sessions", json=body).json()
    client.app.state.container.store.get(first["session_id"]).config["safety_enabled"] = True
    assert client.post("/sessions", json=body).status_code == 201


# Kết thúc phải xóa ảnh và tham chiếu tài nguyên, kể cả trước khi socket đóng.
def test_delete_releases_private_connection_data(client, session):
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        activate_session(socket)
        stored = client.app.state.container.store.get(session["id"])
        connection = stored.resource
        assert connection.latest_image is not None
        client.delete("/sessions/" + session["id"], headers=session["headers"])
        assert connection.latest_image is None
        assert connection.lifecycle.image is None
        assert stored.resource is None


# Heartbeat kiểm tra lại Safety đã lỗi bằng ảnh mới, không giữ lỗi vĩnh viễn.
def test_heartbeat_restores_safety_after_provider_recovers(client, session):
    c = client.app.state.container
    detector = AsyncMock(side_effect=RuntimeError("provider"))
    c.settings.safety_enabled = True
    c.store.get(session["id"]).config["safety_enabled"] = True
    client.app.state.container = replace(
        c, ai=replace(c.ai, safety_detector=SimpleNamespace(detect=detector))
    )
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        activate_session(socket)
        detector.side_effect = None
        detector.return_value = []
        socket.send_json({"type": "ping"})
        assert socket.receive_json()["safety_available"] is True


# Ảnh cũ, ảnh tương lai và PCM lỗi đều không được kích hoạt.
@pytest.mark.parametrize(
    "age,color,audio",
    [
        (5, 100, b"\x01\x00" * 160),
        (-5, 100, b"\x01\x00" * 160),
        (0, 100, b""),
        (0, 100, b"odd"),
    ],
)
def test_invalid_validation_data_never_activates(client, session, age, color, audio):
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        connected = socket.receive_json()
        image = io.BytesIO()
        Image.new("RGB", (32, 32), (color, color, color)).save(image, "JPEG")
        payload = struct.pack(">Q", int((time.time() - age) * 1000)) + image.getvalue()
        socket.send_bytes(encode_frame(Kind.TIMED_IMAGE, 0, payload))
        socket.send_json(
            {
                "type": "SESSION_READY",
                "connection_id": connected["connection_id"],
                "audio": base64.b64encode(audio).decode(),
            }
        )
        assert socket.receive_json()["type"] == "SESSION_TEST_FAILED"
        socket.send_json({"type": "ping"})
        assert socket.receive_json()["state"] == "WAITING_ACTIVATION"


# Độ sáng không chứng minh ống kính bị che và không được khóa toàn bộ phiên.
@pytest.mark.parametrize("color", [0, 255])
def test_decodable_dark_or_bright_frame_can_activate(client, session, color):
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        connected = socket.receive_json()
        image = io.BytesIO()
        Image.new("RGB", (32, 32), (color, color, color)).save(image, "JPEG")
        payload = struct.pack(">Q", int(time.time() * 1000)) + image.getvalue()
        socket.send_bytes(encode_frame(Kind.TIMED_IMAGE, 0, payload))
        socket.send_json(
            {
                "type": "SESSION_READY",
                "connection_id": connected["connection_id"],
                "audio": base64.b64encode(b"\x01\x00" * 160).decode(),
            }
        )
        assert socket.receive_json()["type"] == "SESSION_ACTIVE"


# Lỗi kiểm tra phải chỉ rõ dữ liệu thiếu thay vì suy đoán người dùng che camera.
@pytest.mark.parametrize(
    "audio,code",
    [
        ("bad!", "INVALID_AUDIO"),
        ("AQABAA==", "INVALID_AUDIO"),
        (base64.b64encode(b"\x01\x00" * 160).decode(), "IMAGE_MISSING"),
    ],
)
def test_validation_failure_identifies_input(client, session, audio, code):
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        connected = socket.receive_json()
        socket.send_json(
            {"type": "SESSION_READY", "connection_id": connected["connection_id"], "audio": audio}
        )
        failure = socket.receive_json()
        assert failure["type"] == "SESSION_TEST_FAILED"
        assert failure["code"] == code
        assert failure["connection_id"] == connected["connection_id"]
        assert "che ống kính" not in failure["message"]


# Trạng thái HTTP cũng phải phản ánh lỗi Safety đã phát qua WebSocket.
def test_http_status_tracks_safety_worker_failure(client, session):
    c = client.app.state.container
    c.settings.safety_enabled = True
    c.store.get(session["id"]).config["safety_enabled"] = True
    client.app.state.container = replace(
        c, ai=replace(c.ai, safety_detector=SimpleNamespace(detect=AsyncMock(return_value=[])))
    )
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        activate_session(socket)
        connection = c.store.get(session["id"]).resource
        client.portal.call(connection.safety._status, "SAFETY_UNAVAILABLE")
        assert socket.receive_json()["type"] == "SAFETY_UNAVAILABLE"
        status = client.get("/sessions/" + session["id"], headers=session["headers"]).json()
        assert status["safety_available"] is False
