import asyncio
import json

import httpx
import pytest

from hina.modules.reading.api import OcrApi, OcrError


# Gọi client thật với máy chủ giả, trả kết quả đọc và nội dung đã gửi đi.
def read(content="", *, status=200, finish="stop"):
    sent = {}

    def handle(request):
        sent.update(json.loads(request.content), url=str(request.url))
        choice = {"finish_reason": finish, "message": {"content": content}}
        return httpx.Response(status, json={"choices": [choice]})

    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handle)) as http:
            return await OcrApi(http, "https://example.test", "key", "deepseek-vision", 5).read(b"image")

    return asyncio.run(run()), sent


def test_reads_lines_in_order_with_the_configured_model():
    result, sent = read("THUỐC  HẠ SỐT\n\nNgày uống 3 lần")
    assert [region.text for region in result.regions] == ["THUỐC HẠ SỐT", "Ngày uống 3 lần"]
    assert [region.order for region in result.regions] == [0, 1]
    assert all(region.confidence == 1 for region in result.regions)
    assert sent["model"] == "deepseek-vision" and sent["reasoning_effort"] == "none"
    assert sent["url"] == "https://example.test/v1/openai/chat/completions"


def test_unreadable_lines_keep_zero_confidence_and_no_text_is_empty():
    result, _ = read("Hạn dùng\nKHONG_RO")
    assert [region.confidence for region in result.regions] == [1, 0]
    assert read("KHONG_CO_CHU")[0].regions == []


@pytest.mark.parametrize(
    ("kwargs", "code"),
    [({"status": 403}, "OCR_UNAVAILABLE"), ({"finish": "length"}, "OCR_INVALID_RESULT")],
)
def test_failures_keep_their_own_code(kwargs, code):
    with pytest.raises(OcrError) as error:
        read("x", **kwargs)
    assert error.value.code == code


# Model chính không thấy chữ thì hỏi thêm model ảnh trước khi kết luận không có chữ.
def test_second_model_is_asked_only_when_the_first_sees_nothing():
    asked = []

    def handle(request):
        model = json.loads(request.content)["model"]
        asked.append(model)
        content = "KHONG_CO_CHU" if model == "first" else "C2"
        return httpx.Response(
            200, json={"choices": [{"finish_reason": "stop", "message": {"content": content}}]}
        )

    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handle)) as http:
            return await OcrApi(http, "https://example.test", "key", "first", 5, backup="second").read(
                b"image"
            )

    assert [region.text for region in asyncio.run(run()).regions] == ["C2"]
    assert asked == ["first", "second"]
