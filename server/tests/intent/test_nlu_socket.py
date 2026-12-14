from dataclasses import replace
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest
from conftest import activate_session

from hina.core.limits import ProcessingLimits
from hina.modules.chat.api import GeneralResult
from hina.modules.intent.model import NluIntent, NluResult
from hina.modules.request.service import RequestPipeline
from hina.modules.session.protocol import Kind, encode_frame
from hina.modules.speech.asr_api import AsrResult

PCM = b"\x01\x00" * 4000


def item(**changes):
    fields = dict(
        intent="GENERAL_QA",
        intent_confidence=0.9,
        scope="NONE",
        target_obj=None,
        target_confidence=None,
        target_status="NO_TARGET",
        query="Một tuần có mấy ngày?",
    )
    return NluIntent(**(fields | changes))


def result(*items):
    return NluResult(request_id=7, intents=list(items))


def install(client, outputs, texts=("câu gốc", "bổ sung"), nlu_timeout=3):
    c = client.app.state.container
    ai = replace(
        c.ai,
        asr=SimpleNamespace(transcribe=AsyncMock(side_effect=[AsrResult(t, 0.99) for t in texts])),
        nlu=SimpleNamespace(parse=AsyncMock(side_effect=outputs)),
        tts=SimpleNamespace(synthesize=AsyncMock(return_value=b"")),
        general_qa=SimpleNamespace(
            answer=AsyncMock(return_value=GeneralResult(status="SUCCESS", response_text="Bảy ngày."))
        ),
    )
    client.app.state.container = replace(
        c,
        ai=ai,
        pipeline=RequestPipeline(ai, limits=ProcessingLimits(_env_file=None, nlu_timeout_s=nlu_timeout)),
    )
    return ai


def send_audio(socket, prompt=None):
    rid = 7 if prompt is None else getattr(socket, "next_audio_id", 8)
    if prompt is not None:
        socket.next_audio_id = rid + 1
        socket.send_json(
            {
                "type": "request_context",
                "request_id": rid,
                "parent_request_id": 7,
                "confirmation_id": prompt["confirmation_id"],
            }
        )
    socket.send_bytes(encode_frame(Kind.AUDIO, rid, PCM))
    assert socket.receive_json() == {"type": "AUDIO_RECEIVED", "request_id": rid}


def test_clarification_reuses_request_id_and_combines_original_text(client, session):
    unclear = item(intent="UNKNOWN", intent_confidence=0.5, query="câu gốc")
    ai = install(client, [result(unclear), result(item())])
    with client.websocket_connect("/ws", headers=session["headers"]) as ws:
        activate_session(ws)
        send_audio(ws)
        prompt = ws.receive_json()
        assert prompt["type"] == "INTENT_CLARIFICATION_REQUIRED"
        send_audio(ws, prompt)
        assert ws.receive_json()["type"] == "TTS_FALLBACK"
        reply = ws.receive_json()
        assert reply["request_id"] == 7 and reply["type"] == "result"
        assert reply["text"] == "Bảy ngày."
        assert reply["intents"][0]["intent"] == "GENERAL_QA"
    second_text, second_id = ai.nlu.parse.await_args_list[1].args
    assert "câu gốc" in second_text and "bổ sung" in second_text and second_id == 7


@pytest.mark.parametrize("implicit", [False, True])
def test_target_confirmation_preserves_provider_score(client, session, implicit):
    candidate = item(
        intent="READ_TEXT",
        scope="OBJECT",
        query="Đọc hộp sữa",
        target_obj="hộp sữa",
        target_confidence=0.6,
        target_status="CANDIDATE",
    )
    ai = install(client, [result(candidate)], texts=("đọc hộp sữa", "đúng rồi"))
    with client.websocket_connect("/ws", headers=session["headers"]) as ws:
        activate_session(ws)
        send_audio(ws)
        prompt = ws.receive_json()
        assert prompt["type"] == "TARGET_CONFIRMATION_REQUIRED"
        if implicit:
            ws.send_json({"type": "CONFIRMATION_TIMEOUT", "request_id": 7, "prompt_id": prompt["prompt_id"]})
        else:
            send_audio(ws, prompt)
        assert ws.receive_json()["type"] == "TTS_FALLBACK"
        reply = ws.receive_json()
        target = reply["intents"][0]
        assert target["target_confidence"] == 0.6
        assert target["target_status"] == ("IMPLICIT_ACCEPTED" if implicit else "USER_CONFIRMED")
    ai.nlu.parse.assert_awaited_once()


def test_health_timeout_requires_explicit_target_clarification(client, session):
    candidate = item(
        intent="READ_TEXT",
        scope="OBJECT",
        query="Đọc liều thuốc",
        target_obj="lọ thuốc",
        target_confidence=0.6,
        target_status="CANDIDATE",
    )
    ai = install(client, [result(candidate)], texts=("đọc liều thuốc",))
    with client.websocket_connect("/ws", headers=session["headers"]) as ws:
        activate_session(ws)
        send_audio(ws)
        first = ws.receive_json()
        ws.send_json({"type": "CONFIRMATION_TIMEOUT", "request_id": 7, "prompt_id": first["prompt_id"]})
        second = ws.receive_json()
        assert second["type"] == "TARGET_CLARIFICATION_REQUIRED"
        ws.send_json({"type": "CLARIFICATION_TIMEOUT", "request_id": 7, "prompt_id": second["prompt_id"]})
        assert ws.receive_json()["code"] == "TARGET_CLARIFICATION_FAILED"
    ai.tts.synthesize.assert_not_awaited()


def test_partial_result_runs_only_preserved_valid_intents(client, session):
    unclear = item(intent="UNKNOWN", intent_confidence=0.5, query="yêu cầu chưa rõ")
    ai = install(
        client,
        [result(item(), unclear), result(unclear), result(unclear)],
        texts=("câu gốc", "bổ sung 1", "bổ sung 2"),
    )
    with client.websocket_connect("/ws", headers=session["headers"]) as ws:
        activate_session(ws)
        prompt = None
        for expected_round in (1, 2):
            send_audio(ws, prompt)
            prompt = ws.receive_json()
            assert prompt["prompt_id"] == expected_round
        send_audio(ws, prompt)
        partial = ws.receive_json()
        assert partial["type"] == "NLU_PARTIAL_RESULT"
        assert partial["unresolved"] == ["yêu cầu chưa rõ"]
        assert ws.receive_json()["type"] == "TTS_FALLBACK"
        assert ws.receive_json()["text"] == "Bảy ngày."
    ai.general_qa.answer.assert_awaited_once()


def test_stale_prompt_timeout_is_ignored_and_cancel_clears_dialogue(client, session):
    unclear = item(intent="UNKNOWN", intent_confidence=0.5)
    install(client, [result(unclear)])
    with client.websocket_connect("/ws", headers=session["headers"]) as ws:
        activate_session(ws)
        send_audio(ws)
        prompt = ws.receive_json()
        ws.send_json({"type": "CLARIFICATION_TIMEOUT", "request_id": 7, "prompt_id": prompt["prompt_id"] + 1})
        assert ws.receive_json()["code"] == "INVALID_CONTROL"
        ws.send_json({"type": "cancel", "request_id": 7})
        cancelled = ws.receive_json()
        assert cancelled["type"] == "cancelled" and cancelled["request_id"] == 7
        send_audio(ws)
        assert ws.receive_json()["state"] == "CANCELLED"
