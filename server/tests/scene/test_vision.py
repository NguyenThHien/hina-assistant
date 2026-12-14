import asyncio
import json

import httpx
import pytest

from hina.core.limits import ProcessingLimits
from hina.modules.chat.api import GeneralQaApi
from hina.modules.scene.api import VisualResult, VlmApi
from hina.modules.scene.service import TargetClarification, visual_response
from hina.shared.deepinfra import ContentBlocked
from hina.shared.http import ApiInvalidResult, ApiTimeout


# Phản hồi giả có đúng vỏ chat API; chỉ nội dung được thay giữa các ca.
def completion(data, *, finish="stop"):
    content = data if isinstance(data, str) else json.dumps(data)
    return {"choices": [{"finish_reason": finish, "message": {"content": content}}]}


# Gọi client thật với máy chủ giả, trả kết quả và nội dung đã gửi đi.
def analyze(reply, target=None, *, finish="stop", mode="qa"):
    sent = {}

    def provider(request):
        sent.update(json.loads(request.content))
        return httpx.Response(200, json=completion(reply, finish=finish))

    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(provider)) as http:
            vlm = VlmApi(http, "https://example.test", "key", "image-model")
            return await vlm.analyze(b"image", "Có gì?", target, mode=mode)

    return asyncio.run(run()), sent


# Model trả lời bằng câu thường; ép khuôn JSON làm nó gắn cờ "ảnh mờ" sai.
def test_visual_answer_is_plain_text_from_the_image_model():
    answer, sent = analyze("Có một chiếc ghế bên trái.")
    assert answer.text == "Có một chiếc ghế bên trái." and answer.target_status == "NO_TARGET"
    assert sent["model"] == "image-model" and "response_format" not in sent
    assert sent["messages"][1]["content"][1]["image_url"]["url"].startswith("data:image/jpeg;base64,")


@pytest.mark.parametrize(("reply", "finish"), [(" ", "stop"), ("Một phần", "length")])
def test_empty_or_cut_answer_is_rejected(reply, finish):
    with pytest.raises(ApiInvalidResult):
        analyze(reply, finish=finish)


# Không tìm thấy hoặc có nhiều vật thì không đọc mô tả thay cho vật người dùng hỏi.
def test_missing_or_ambiguous_target_is_not_described():
    missing, _ = analyze("KHONG_THAY", "cửa")
    text = visual_response(missing, "cửa", caption=False)
    assert "chưa xác định được cửa" in text
    several, _ = analyze("NHIEU_VAT", "chai")
    with pytest.raises(TargetClarification):
        visual_response(several, "chai", caption=False)


# Kiến thức chung không gửi ảnh và không để phản hồi bị cắt thành kết quả thành công.
@pytest.mark.parametrize("finish,error", [("length", ApiInvalidResult), ("content_filter", ContentBlocked)])
def test_general_qa_rejects_truncation_and_refusal(finish, error):
    async def run():
        def provider(request):
            body = json.loads(request.content)
            assert isinstance(body["messages"][1]["content"], str)
            return httpx.Response(
                200, json=completion({"status": "SUCCESS", "response_text": "Nội dung"}, finish=finish)
            )

        async with httpx.AsyncClient(transport=httpx.MockTransport(provider)) as http:
            await GeneralQaApi(http, "https://example.test", "key", "text-model").answer(
                "Một tuần có mấy ngày?"
            )

    with pytest.raises(error):
        asyncio.run(run())


# Hạn chờ thực sự hủy API đang chờ, không chỉ cấu hình timeout của socket.
def test_visual_timeout_cancels_call():
    cancelled = []

    async def run():
        async def provider(request):
            try:
                await asyncio.Event().wait()
            finally:
                cancelled.append(True)

        async with httpx.AsyncClient(transport=httpx.MockTransport(provider)) as http:
            limits = ProcessingLimits(_env_file=None, vlm_timeout_s=0.01)
            await VlmApi(http, "https://example.test", "key", "image-model", limits).analyze(
                b"image", "Có gì?"
            )

    with pytest.raises(ApiTimeout):
        asyncio.run(run())
    assert cancelled == [True]


# Câu trả lời của model không được coi là bảo đảm an toàn.
def test_image_answer_cannot_authorize_crossing_without_verified_measurements():
    answer = VisualResult(target_status="NO_TARGET", text="Bạn có thể sang đường.")
    text = visual_response(answer, None, caption=False, query="Tôi có thể sang đường không?")
    assert "chưa đủ dữ liệu" in text
    assert "Bạn có thể sang đường." not in text
