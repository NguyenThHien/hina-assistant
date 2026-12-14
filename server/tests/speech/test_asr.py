import asyncio
import json
import time
from dataclasses import replace
from types import SimpleNamespace
from unittest.mock import AsyncMock

import httpx
import pytest
from conftest import activate_session

from hina.core.limits import ProcessingLimits
from hina.modules.intent.model import NluIntent, NluResult
from hina.modules.request.service import RequestPipeline
from hina.modules.session.protocol import Kind, encode_frame
from hina.modules.speech.asr_api import AsrApi, AsrError, AsrResult
from hina.shared.audio import prepare_audio, prepare_request_audio


def test_gateway_audio_preprocessing_preserves_wav_and_rejects_truncation():
    pcm = b"\x01\x00" * 1600
    wav = prepare_audio(pcm)
    assert prepare_request_audio(pcm) == wav
    assert prepare_request_audio(wav) == wav
    with pytest.raises(ValueError):
        prepare_request_audio(wav[:-3])


def test_deepgram_sends_wav_and_keeps_provider_confidence():
    wav = prepare_audio(b"\x01\x00" * 4000)

    def respond(request):
        assert request.url.path == "/v1/listen"
        assert request.url.params["model"] == "nova-3"
        assert request.url.params["language"] == "vi"
        # Gợi ý từ khóa làm sai câu thường ("Mô tả" thành "Mua tại"), không được thêm lại.
        assert "keyterm" not in request.url.params
        assert request.headers["Authorization"] == "Token private-test-key"
        assert request.headers["Content-Type"] == "audio/wav"
        assert request.content == wav
        return httpx.Response(
            200,
            json={
                "results": {
                    "channels": [
                        {
                            "alternatives": [
                                {
                                    "transcript": " Xin chào ",
                                    "confidence": 0.91,
                                    "words": [{"confidence": 0.1}],
                                }
                            ]
                        }
                    ]
                }
            },
        )

    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(respond)) as http:
            return await AsrApi(http, "private-test-key").transcribe(wav)

    assert asyncio.run(run()) == AsrResult(" Xin chào ", 0.91)


@pytest.mark.parametrize(
    "status,code",
    [
        (401, "ASR_UNAVAILABLE"),
        (403, "ASR_UNAVAILABLE"),
        (429, "ASR_UNAVAILABLE"),
        (503, "ASR_UNAVAILABLE"),
        (400, "ASR_PROCESSING_ERROR"),
    ],
)
def test_provider_status_is_sanitized(status, code):
    async def run():
        transport = httpx.MockTransport(lambda _: httpx.Response(status, text="private upstream secret"))
        async with httpx.AsyncClient(transport=transport) as http:
            await AsrApi(http, "secret").transcribe(b"wav")

    with pytest.raises(AsrError) as error:
        asyncio.run(run())
    assert error.value.code == code
    assert "secret" not in str(error.value)


@pytest.mark.parametrize(
    "body", [None, {}, {"results": {"channels": []}}, {"results": {"channels": [{"alternatives": []}]}}]
)
def test_malformed_provider_result_is_processing_error(body):
    async def run():
        async with httpx.AsyncClient(
            transport=httpx.MockTransport(lambda _: httpx.Response(200, content=json.dumps(body)))
        ) as http:
            await AsrApi(http, "secret").transcribe(b"wav")

    with pytest.raises(AsrError) as error:
        asyncio.run(run())
    assert error.value.code == "ASR_PROCESSING_ERROR"


@pytest.mark.parametrize(
    "text,confidence,code",
    [
        ("", 0.9, "ASR_EMPTY_RESULT"),
        ("   ", None, "ASR_EMPTY_RESULT"),
        ("Xin chào", 0.8, "ASR_LOW_CONFIDENCE"),
        ("Xin chào", 0.79, "ASR_LOW_CONFIDENCE"),
        ("Xin chào", None, "ASR_INVALID_CONFIDENCE"),
        ("Xin chào", True, "ASR_INVALID_CONFIDENCE"),
        ("Xin chào", "0.99", "ASR_INVALID_CONFIDENCE"),
        ("Xin chào", float("nan"), "ASR_INVALID_CONFIDENCE"),
        ("Xin chào", float("inf"), "ASR_INVALID_CONFIDENCE"),
        ("Xin chào", -0.1, "ASR_INVALID_CONFIDENCE"),
        ("Xin chào", 1.1, "ASR_INVALID_CONFIDENCE"),
        ("Xin chào", 10**1000, "ASR_INVALID_CONFIDENCE"),
    ],
)
def test_invalid_recognition_never_reaches_nlu_or_tts(text, confidence, code):
    ai = SimpleNamespace(
        asr=SimpleNamespace(transcribe=AsyncMock(return_value=AsrResult(text, confidence))),
        nlu=SimpleNamespace(parse=AsyncMock()),
        tts=SimpleNamespace(synthesize=AsyncMock()),
    )
    with pytest.raises(AsrError) as error:
        asyncio.run(RequestPipeline(ai).handle(b"audio", None))
    assert error.value.code == code
    ai.nlu.parse.assert_not_awaited()
    ai.tts.synthesize.assert_not_awaited()


def test_valid_recognition_passes_trimmed_text_to_nlu():
    ai = SimpleNamespace(
        asr=SimpleNamespace(transcribe=AsyncMock(return_value=AsrResult(" tiếp tục ", 0.800001))),
        nlu=SimpleNamespace(
            parse=AsyncMock(
                return_value=NluResult(
                    request_id=1,
                    intents=[
                        NluIntent(
                            intent="DESCRIBE_SCENE",
                            intent_confidence=0.9,
                            scope="SCENE",
                            target_obj=None,
                            target_confidence=None,
                            target_status="NO_TARGET",
                            query="tiếp tục",
                        )
                    ],
                )
            )
        ),
        tts=SimpleNamespace(synthesize=AsyncMock(return_value=b"")),
    )
    asyncio.run(RequestPipeline(ai).handle(b"audio", None))
    ai.nlu.parse.assert_awaited_once_with("tiếp tục", 1)


def test_asr_deadline_cancels_provider_and_does_not_call_nlu():
    cancelled = []

    async def stalled(_):
        try:
            await asyncio.sleep(60)
        finally:
            cancelled.append(True)

    ai = SimpleNamespace(asr=SimpleNamespace(transcribe=stalled), nlu=SimpleNamespace(parse=AsyncMock()))
    with pytest.raises(AsrError) as error:
        asyncio.run(
            RequestPipeline(ai, limits=ProcessingLimits(_env_file=None, asr_timeout_s=0.01)).handle(
                b"audio", None
            )
        )
    assert error.value.code == "ASR_TIMEOUT"
    assert cancelled == [True]
    ai.nlu.parse.assert_not_awaited()


@pytest.mark.parametrize(
    "failure,code",
    [
        (httpx.ConnectError("private"), "ASR_UNAVAILABLE"),
        (httpx.ReadTimeout("private"), "ASR_TIMEOUT"),
    ],
)
def test_provider_transport_errors(failure, code):
    def respond(_):
        raise failure

    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(respond)) as http:
            await AsrApi(http, "secret").transcribe(b"wav")

    with pytest.raises(AsrError) as error:
        asyncio.run(run())
    assert error.value.code == code


def install_asr(client, transcribe, timeout=5):
    c = client.app.state.container
    ai = replace(
        c.ai,
        asr=SimpleNamespace(transcribe=transcribe),
        nlu=SimpleNamespace(parse=AsyncMock()),
        tts=SimpleNamespace(synthesize=AsyncMock()),
    )
    client.app.state.container = replace(
        c,
        ai=ai,
        pipeline=RequestPipeline(ai, limits=ProcessingLimits(_env_file=None, asr_timeout_s=timeout)),
    )
    return ai


@pytest.mark.parametrize(
    "payload",
    [
        b"",
        b"abc",
        b"RIFFbad-wave",
        bytes.fromhex("524946460c000000574156454a554e4b640000007878"),
        b"\x00\x00" * 160001,
        prepare_audio(b"\x00\x00" * 4000) + b"\x00" * 400000,
    ],
)
def test_invalid_audio_is_acknowledged_without_calling_asr(client, session, payload):
    ai = install_asr(client, AsyncMock())
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        activate_session(socket)
        socket.send_bytes(encode_frame(Kind.AUDIO, 12, payload))
        assert socket.receive_json() == {"type": "AUDIO_RECEIVED", "request_id": 12}
        assert socket.receive_json() == {
            "type": "error",
            "request_id": 12,
            "session_id": session["id"],
            "request_seq": 1,
            "code": "INVALID_AUDIO",
            "message": "Không thể xử lý âm thanh. Bạn vui lòng nói lại.",
        }
        socket.send_json({"type": "ping"})
        assert socket.receive_json()["type"] == "pong"
    ai.asr.transcribe.assert_not_awaited()


def test_websocket_asr_timeout_keeps_connection_responsive(client, session):
    async def stalled(_):
        await asyncio.sleep(60)

    ai = install_asr(client, stalled, timeout=0.03)
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        activate_session(socket)
        socket.send_bytes(encode_frame(Kind.AUDIO, 7, b"\x01\x00" * 4000))
        assert socket.receive_json() == {"type": "AUDIO_RECEIVED", "request_id": 7}
        socket.send_json({"type": "ping"})
        assert socket.receive_json()["type"] == "pong"
        error = socket.receive_json()
        assert error["request_id"] == 7 and error["code"] == "ASR_TIMEOUT"
    ai.nlu.parse.assert_not_awaited()
    ai.tts.synthesize.assert_not_awaited()


def test_preprocessing_deadline_and_recovery(client, session, monkeypatch):
    import hina.modules.speech.asr as speech_input

    original = speech_input.prepare_request_audio

    def slow(*args):
        time.sleep(1.15)
        return original(*args)

    monkeypatch.setattr(speech_input, "prepare_request_audio", slow)
    ai = install_asr(client, AsyncMock(return_value=AsrResult("", 0)))
    with client.websocket_connect("/ws", headers=session["headers"]) as socket:
        activate_session(socket)
        socket.send_bytes(encode_frame(Kind.AUDIO, 1, b"\x01\x00" * 4000))
        assert socket.receive_json()["type"] == "AUDIO_RECEIVED"
        error = socket.receive_json()
        assert error["code"] == "INVALID_AUDIO" and error["request_id"] == 1
        ai.asr.transcribe.assert_not_awaited()
        monkeypatch.setattr(speech_input, "prepare_request_audio", original)
        socket.send_bytes(encode_frame(Kind.AUDIO, 2, b"\x01\x00" * 4000))
        assert socket.receive_json() == {"type": "AUDIO_RECEIVED", "request_id": 2}
        error = socket.receive_json()
        assert error["code"] == "ASR_EMPTY_RESULT" and error["request_id"] == 2
