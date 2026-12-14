import base64
import io
import os
import struct
import time

from PIL import Image

os.environ.setdefault("HINA_JWT_SECRET", "test-secret-not-for-prod-0123456789abcdef")
os.environ["HINA_DEBUG"] = "true"
os.environ["DEEPGRAM_API_KEY"] = "test-key-not-for-network-calls"
os.environ["DEEPINFRA_API_KEY"] = "test-deepinfra-key-not-for-network-calls"
os.environ["NLU_MODEL"] = "test-nlu-model"
os.environ["TTS_MODEL"] = "test-tts-model"
os.environ["VOICE_ID"] = "test-voice"
os.environ["HINA_SAFETY_FRAME_TIMEOUT_S"] = "10"
os.environ["HINA_SAFETY_ENABLED"] = "false"

import pytest  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from hina.main import create_app  # noqa: E402
from hina.modules.session.protocol import Kind, encode_frame  # noqa: E402


@pytest.fixture
def client():
    with TestClient(create_app()) as c:
        yield c


@pytest.fixture
def session(client):
    body = client.post("/sessions").json()
    return {"id": body["session_id"], "headers": {"Authorization": f"Bearer {body['token']}"}}


# Tạo ảnh và PCM mới để các kiểm thử nghiệp vụ đi qua bước kích hoạt thật.
def activate_session(socket):
    connected = socket.receive_json()
    assert connected["type"] == "SESSION_CONNECTED"
    image = io.BytesIO()
    Image.new("RGB", (32, 32), (100, 120, 140)).save(image, "JPEG")
    socket.send_bytes(
        encode_frame(Kind.TIMED_IMAGE, 0, struct.pack(">Q", int(time.time() * 1000)) + image.getvalue())
    )
    socket.send_json(
        {
            "type": "SESSION_READY",
            "connection_id": connected["connection_id"],
            "audio": base64.b64encode(b"\x01\x00" * 160).decode(),
        }
    )
    active = socket.receive_json()
    assert active["type"] == "SESSION_ACTIVE"
    return connected
