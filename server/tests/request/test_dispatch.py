import asyncio
from types import SimpleNamespace
from unittest.mock import AsyncMock

import httpx

from hina.core.limits import ProcessingLimits
from hina.modules.chat.api import GeneralQaApi, GeneralResult
from hina.modules.intent.model import NluIntent, NluResult
from hina.modules.objects.api import Detection
from hina.modules.reading.api import OcrResult
from hina.modules.request.service import RequestPipeline
from hina.modules.scene.api import VisualResult
from hina.modules.speech.asr_api import AsrResult


def item(intent, scope, query, target=None):
    return NluIntent(
        intent=intent,
        intent_confidence=0.9,
        scope=scope,
        query=query,
        target_obj=target,
        target_confidence=0.9 if target else None,
        target_status="IDENTIFIED" if target else "NO_TARGET",
    )


def services(*items):
    return SimpleNamespace(
        asr=SimpleNamespace(transcribe=AsyncMock(return_value=AsrResult("câu hỏi", 0.99))),
        nlu=SimpleNamespace(parse=AsyncMock(return_value=NluResult(request_id=7, intents=list(items)))),
        tts=SimpleNamespace(synthesize=AsyncMock(return_value=b"audio")),
        general_qa=SimpleNamespace(
            answer=AsyncMock(
                return_value=GeneralResult(status="SUCCESS", response_text="Một tuần có bảy ngày.")
            )
        ),
        object_detector=SimpleNamespace(
            detect=AsyncMock(return_value=[Detection("bottle", (0.1, 0.2, 0.3, 0.8), 0.95)])
        ),
        target_finder=SimpleNamespace(
            detect=AsyncMock(return_value=[Detection("chai", (0.1, 0.2, 0.3, 0.8), 0.95)])
        ),
        vlm=SimpleNamespace(
            analyze=AsyncMock(
                return_value=VisualResult(target_status="NO_TARGET", text="Đang có người đi bộ.")
            )
        ),
    )


# Chữ đọc được thường dài: để điện thoại đọc ngay, không chờ tạo giọng ở Server.
def test_reading_result_is_spoken_by_the_phone_without_server_voice():
    ai = services(item("READ_TEXT", "FULL_IMAGE", "Đọc chữ"))
    ai.ocr = SimpleNamespace(read=AsyncMock(return_value=OcrResult(regions=[])))
    reply = asyncio.run(RequestPipeline(ai).handle(b"audio", b"image", request_id=7))
    assert reply.tts_fallback and not reply.audio
    ai.tts.synthesize.assert_not_awaited()


def test_general_question_does_not_require_image_or_call_visual_model():
    ai = services(item("GENERAL_QA", "NONE", "Một tuần có mấy ngày?"))
    reply = asyncio.run(RequestPipeline(ai).handle(b"audio", None, request_id=7))
    assert reply.text == "Một tuần có bảy ngày."
    ai.general_qa.answer.assert_awaited_once_with("Một tuần có mấy ngày?")
    ai.vlm.analyze.assert_not_awaited()
    assert reply.nlu_result.request_id == 7


def test_object_query_reports_direction_and_does_not_invent_distance():
    ai = services(item("OBJECT_QUERY", "OBJECT", "Chai ở đâu, cách bao xa?", "chai"))
    reply = asyncio.run(RequestPipeline(ai).handle(b"audio", b"image", request_id=7))
    assert "bên trái" in reply.text
    assert "chưa có dữ liệu đo khoảng cách" in reply.text
    ai.vlm.analyze.assert_not_awaited()


def test_multi_intent_dispatch_preserves_both_queries_and_synthesizes_once():
    ai = services(
        item("GENERAL_QA", "NONE", "Một tuần có mấy ngày?"),
        item("SCENE_QA", "SCENE", "Mọi người đang làm gì?"),
    )
    limits = ProcessingLimits(_env_file=None)
    reply = asyncio.run(RequestPipeline(ai, limits=limits).handle(b"audio", b"image", request_id=7))
    assert reply.intent == "MULTI_INTENT"
    assert "bảy ngày" in reply.text and "đi bộ" in reply.text
    ai.general_qa.answer.assert_awaited_once()
    ai.vlm.analyze.assert_awaited_once_with(b"image", "Mọi người đang làm gì?", None, mode="qa")
    ai.tts.synthesize.assert_awaited_once()


def test_general_qa_uses_configured_provider_and_never_attaches_an_image():
    def respond(request):
        import json

        body = json.loads(request.content)
        assert body["model"] == "configured-model"
        assert request.headers["Authorization"] == "Bearer fake-key"
        assert all(isinstance(message["content"], str) for message in body["messages"])
        return httpx.Response(
            200,
            json={
                "choices": [
                    {
                        "finish_reason": "stop",
                        "message": {
                            "content": json.dumps(
                                {"status": "SUCCESS", "response_text": "Một tuần có bảy ngày."}
                            )
                        },
                    }
                ]
            },
        )

    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(respond)) as http:
            return await GeneralQaApi(
                http, "https://api.deepinfra.com", "fake-key", "configured-model"
            ).answer("Một tuần có mấy ngày?")

    assert asyncio.run(run()).response_text == "Một tuần có bảy ngày."
