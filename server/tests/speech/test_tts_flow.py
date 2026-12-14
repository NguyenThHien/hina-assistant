import asyncio
from dataclasses import replace
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest
from conftest import activate_session
from pydantic import ValidationError

from hina.core.limits import ProcessingLimits
from hina.core.settings import Settings
from hina.modules.request.model import Reply
from hina.modules.request.service import RequestPipeline
from hina.modules.session.protocol import Kind, encode_frame
from hina.shared.audio import prepare_audio


# Gọi đúng khâu tổng hợp để kiểm tra fallback không phụ thuộc ASR/NLU.
@pytest.mark.parametrize("audio", [b"", b"not audio", prepare_audio(b"\x00\x00" * 100)[:-1]])
def test_invalid_tts_audio_keeps_original_text(audio):
    ai = SimpleNamespace(tts=SimpleNamespace(synthesize=AsyncMock(return_value=audio)))
    reply = asyncio.run(RequestPipeline(ai).speech_output.reply("GENERAL_QA", "Nội dung gốc."))
    assert reply.audio == b""
    assert reply.text == "Nội dung gốc."
    assert reply.tts_fallback is True


# Tổng hợp quá hạn phải hủy tác vụ rồi giữ nguyên toàn bộ văn bản.
def test_tts_timeout_cancels_provider():
    cancelled = []

    async def slow(text):
        try:
            await asyncio.Event().wait()
        finally:
            cancelled.append(True)

    ai = SimpleNamespace(tts=SimpleNamespace(synthesize=slow))
    reply = asyncio.run(
        RequestPipeline(ai, limits=ProcessingLimits(_env_file=None, tts_timeout_s=0.01)).speech_output.reply(
            "GENERAL_QA", "Bản gốc."
        )
    )
    assert cancelled and reply.tts_fallback and not reply.audio


# Cho phép chỉnh hạn chờ theo môi trường nhưng không nhận giá trị âm.
def test_tts_configuration_is_adjustable():
    assert Settings(tts_timeout_s=3.1).tts_timeout_s == 3.1
    with pytest.raises(ValidationError):
        Settings(tts_timeout_s=-1)


# Dùng gateway thật, chỉ thay bước tạo nội dung bằng kết quả tổng hợp có kiểm soát.
def install_reply(client, *, fallback=False):
    container = client.app.state.container
    audio = b"" if fallback else prepare_audio(b"\x00\x00" * 100)
    reply = Reply("GENERAL_QA", "Văn bản riêng trong phiên.", audio, tts_fallback=fallback)
    handler = AsyncMock(return_value=reply)
    client.app.state.container = replace(
        container, pipeline=SimpleNamespace(handle=handler, speech_input=container.pipeline.speech_input)
    )


def test_initial_fallback_precedes_result_without_binary_audio(client, session):
    install_reply(client, fallback=True)
    with client.websocket_connect("/ws", headers=session["headers"]) as ws:
        activate_session(ws)
        ws.send_bytes(encode_frame(Kind.AUDIO, 4, b"\x00\x00" * 100))
        assert ws.receive_json()["type"] == "AUDIO_RECEIVED"
        fallback = ws.receive_json()
        assert fallback["type"] == "TTS_FALLBACK" and fallback["request_id"] == 4
        assert fallback["text"] == "Văn bản riêng trong phiên."
        assert fallback["message"] == "Hina sẽ đọc nội dung bằng giọng nói trên thiết bị."
        assert ws.receive_json()["type"] == "result"


def test_decode_error_recovers_matching_text_only_and_cancel_clears_it(client, session):
    install_reply(client)
    with client.websocket_connect("/ws", headers=session["headers"]) as ws:
        activate_session(ws)
        ws.send_bytes(encode_frame(Kind.AUDIO, 4, b"\x00\x00" * 100))
        assert ws.receive_json()["type"] == "AUDIO_RECEIVED"
        assert ws.receive_bytes()
        assert ws.receive_json()["type"] == "result"
        for invalid in [True, 3, "4"]:
            ws.send_json({"type": "AUDIO_DECODE_ERROR", "request_id": invalid})
            assert ws.receive_json()["type"] == "error"
        ws.send_json({"type": "AUDIO_DECODE_ERROR", "request_id": 4})
        fallback = ws.receive_json()
        assert fallback["type"] == "TTS_FALLBACK" and fallback["request_id"] == 4
        assert fallback["text"] == "Văn bản riêng trong phiên."
        ws.send_json({"type": "cancel", "request_id": 4})
        assert ws.receive_json()["type"] == "cancelled"
        ws.send_json({"type": "AUDIO_DECODE_ERROR", "request_id": 4})
        assert ws.receive_json()["type"] == "error"


# Kết quả của kết nối khác không bao giờ được truy xuất bằng cùng mã yêu cầu.
def test_decode_error_cannot_read_other_session(client, session):
    other = client.post("/sessions").json()
    with client.websocket_connect("/ws", headers={"Authorization": "Bearer " + other["token"]}) as ws:
        activate_session(ws)
        ws.send_json({"type": "AUDIO_DECODE_ERROR", "request_id": 4})
        assert ws.receive_json()["code"] == "INVALID_REQUEST"
