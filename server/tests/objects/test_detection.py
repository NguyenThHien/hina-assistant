import asyncio
import io
import json

import httpx
import pytest
from PIL import Image

from hina.core.limits import ProcessingLimits
from hina.modules.objects.api import DetectionApi
from hina.modules.objects.finder import TargetDetectionApi
from hina.shared.http import ApiInvalidResult


# Kiểm tra payload theo API thật, giữ nhiều đồ vật và điểm trực tiếp của mô hình.
def test_target_api_preserves_all_instances_and_api_scores():
    data = io.BytesIO()
    Image.new("RGB", (100, 100)).save(data, "JPEG")

    # Hai instance có nhiều đa giác được giữ tách biệt.
    def respond(request):
        body = json.loads(request.content)
        assert request.headers["Authorization"] == "Bearer key"
        assert body["format"] == "polygon"
        assert body["prompts"] == [{"type": "text", "text": "red milk carton"}]
        return httpx.Response(
            200,
            json={
                "prompt_results": [
                    {
                        "predictions": [
                            {"confidence": 0.85, "masks": [[[0, 0], [40, 0], [40, 80], [0, 80]]]},
                            {"confidence": 0.9, "masks": [[[60, 0], [100, 0], [100, 80], [60, 80]]]},
                        ]
                    }
                ]
            },
        )

    # Tạo kết nối trong đúng vòng đời event loop.
    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(respond)) as http:
            return await TargetDetectionApi(http, "key").detect(data.getvalue(), "red milk carton", "read")

    detections = asyncio.run(run())
    assert [item.confidence for item in detections] == [0.85, 0.9]
    assert detections[0].box == (0, 0, 0.4, 0.8)


@pytest.mark.parametrize("score", [True, "0.9", float("nan")])
# Điểm giả hoặc không hữu hạn không được sử dụng trong phát hiện chung.
def test_general_detection_rejects_invalid_confidence(score):
    body = {
        "image": {"width": 100, "height": 100},
        "predictions": [{"class": "chair", "confidence": score, "x": 50, "y": 50, "width": 20, "height": 20}],
    }

    # Dữ liệu không hợp lệ phải trả ngoại lệ xác định, không lộ phản hồi API.
    async def run():
        async with httpx.AsyncClient(
            transport=httpx.MockTransport(lambda request: httpx.Response(200, json=body))
        ) as http:
            await DetectionApi(
                http, "key", "https://provider.test", limits=ProcessingLimits(_env_file=None)
            ).detect(b"image")

    with pytest.raises(ApiInvalidResult):
        asyncio.run(run())
