from fastapi.testclient import TestClient

from hina.ai.base import Intent, NluResult
from hina.debug import MAX_TEXT, DebugLog
from hina.main import create_app


def test_log_serializes_model_output_and_bounds_nested_text():
    log = DebugLog(True)
    log.add("s", 1, "nlu", output=NluResult(Intent.READ_TEXT, details={"text": "x" * (MAX_TEXT + 1)}))
    event = log.events()[0]
    assert event["output"]["intent"] == "READ_TEXT"
    assert len(event["output"]["details"]["text"]) == MAX_TEXT


def test_session_tracks_current_stage_and_forgets_private_media():
    log = DebugLog(True)
    log.add("s", None, "connect")
    log.add("s", 1, "asr:start", status="running")
    log.audio("s", 1, b"\x00\x00" * 16000, b"image-data")
    assert log.sessions()["s"]["stage"] == "asr:start"
    assert log.latest_audio("s", 1).startswith(b"RIFF")
    assert log.latest_frame("s", 1) == b"image-data"
    log.frame("s", b"next-camera-frame")
    assert log.latest_frame("s", 1) == b"image-data"
    assert log.latest_frame("s") == b"next-camera-frame"
    log.forget("s")
    assert log.sessions() == {}
    assert log.latest_audio("s", 1) is None
    assert log.latest_frame("s", 1) is None


def test_debug_media_and_logs_cannot_be_opened_from_lan():
    with TestClient(create_app(), client=("172.16.101.124", 50000)) as http:
        assert http.get("/debug", headers={"X-Forwarded-For": "127.0.0.1"}).status_code == 404
        assert http.get("/debug/events").status_code == 404
        assert http.post("/debug/nlu", json={"text": "đọc chữ"}).status_code == 404
