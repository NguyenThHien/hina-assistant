import pytest
from conftest import activate_session
from starlette.websockets import WebSocketDisconnect

from hina.modules.session.protocol import Kind, encode_frame


def test_health(client):
    assert client.get("/health").json() == {"status": "ok"}


# App chỉ nhận cấu hình công khai, không nhận thông tin dùng xác thực các nhà cung cấp.
def test_client_policy_excludes_server_secrets(client):
    body = client.post("/sessions").json()
    policy = body["client_policy"]
    assert policy["asr_min_confidence"] == client.app.state.container.settings.asr_min_confidence
    assert policy["tts_timeout_s"] == client.app.state.container.settings.tts_timeout_s
    assert not any("key" in name or "secret" in name or "voice_id" in name for name in policy)


def test_delete_requires_matching_token(client, session):
    url = f"/sessions/{session['id']}"
    assert client.delete(url).status_code == 401
    other = client.post("/sessions").json()
    assert client.delete(url, headers={"Authorization": f"Bearer {other['token']}"}).status_code == 403
    assert client.delete(url, headers=session["headers"]).status_code == 204


def test_ws_rejects_missing_token_and_deleted_session(client, session):
    with pytest.raises(WebSocketDisconnect), client.websocket_connect("/ws"):
        pass
    client.delete(f"/sessions/{session['id']}", headers=session["headers"])
    with pytest.raises(WebSocketDisconnect), client.websocket_connect("/ws", headers=session["headers"]):
        pass


# Chạy WebSocket thật; xác thực audio và kết thúc bằng nút không cần gọi model.
def test_session_rejects_invalid_audio_and_ends_after_confirmation(client, session):
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        activate_session(socket)
        socket.send_bytes(encode_frame(Kind.AUDIO, 1, b"abc"))
        assert socket.receive_json() == {"type": "AUDIO_RECEIVED", "request_id": 1}
        assert socket.receive_json()["code"] == "INVALID_AUDIO"
        socket.send_json({"type": "ping"})
        assert socket.receive_json()["type"] == "pong"
        client.app.state.container.store.get(session["id"]).resource.confirming = True
        socket.send_json({"type": "confirm_end", "confirmed": True})
        assert socket.receive_json()["intent"] == "END_SESSION"
        assert socket.receive_json() == {"type": "session_ended"}
        with pytest.raises(WebSocketDisconnect):
            socket.receive_json()
    assert client.app.state.container.store.get(session["id"]) is None
