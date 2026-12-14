import asyncio
import base64
import io
import math

from PIL import Image

from hina.core.limits import ProcessingLimits
from hina.modules.objects.api import Detection, DetectionBoxError, DetectionError
from hina.shared.http import post_json
from hina.shared.validation import valid_box, valid_confidence


class TargetDetectionApi:
    # Tách API tìm theo mô tả khỏi API nhận diện chung và API Safety.
    def __init__(
        self,
        http,
        api_key,
        base_url="https://serverless.roboflow.com",
        translator=None,
        limits: ProcessingLimits | None = None,
    ):
        self._http, self._key, self._base = http, api_key, base_url
        self._translator = translator
        self._limits = limits or ProcessingLimits()

    # Tổng thời hạn bao gồm dịch mô tả, gửi ảnh, nhận và kiểm tra kết quả.
    async def detect(self, image: bytes, target: str, query: str) -> list[Detection]:
        if not self._key.strip():
            raise DetectionError("Chưa cấu hình khóa API Detection.")
        try:
            async with asyncio.timeout(self._limits.detector_timeout_s):
                descriptor = await self._translator.translate(target, query) if self._translator else target
                with Image.open(io.BytesIO(image)) as source:
                    width, height = source.size
                body = await post_json(
                    self._http,
                    self._base.rstrip("/") + "/sam3/concept_segment",
                    headers={"Authorization": "Bearer " + self._key},
                    timeout_s=self._limits.detector_timeout_s,
                    max_response_bytes=self._limits.api_max_response_bytes,
                    payload={
                        "image": {"type": "base64", "value": base64.b64encode(image).decode("ascii")},
                        "prompts": [{"type": "text", "text": descriptor}],
                        "format": "polygon",
                        "output_prob_thresh": self._limits.detection_min_confidence,
                    },
                )
                results = body["prompt_results"]
                if not isinstance(results, list) or len(results) != 1:
                    raise ValueError
                predictions = results[0]["predictions"]
                if not isinstance(predictions, list) or len(predictions) > self._limits.max_detections:
                    raise ValueError
                return [_instance(prediction, target, width, height) for prediction in predictions]
        except DetectionError:
            raise
        except Exception:
            raise DetectionError("Dịch vụ phát hiện đồ vật tạm thời không khả dụng.") from None


# Hợp nhất các đa giác của cùng một instance, không gộp nhiều đồ vật thành một.
def _instance(prediction: dict, target: str, width: int, height: int) -> Detection:
    score = prediction["confidence"]
    if not valid_confidence(score):
        raise DetectionError("Độ tin cậy phát hiện không hợp lệ.")
    try:
        polygons = prediction["masks"]
        if not isinstance(polygons, list) or not polygons:
            raise ValueError
        points = []
        for polygon in polygons:
            if not isinstance(polygon, list) or len(polygon) < 3:
                raise ValueError
            for point in polygon:
                if (
                    not isinstance(point, list)
                    or len(point) != 2
                    or any(type(value) not in (int, float) or not math.isfinite(value) for value in point)
                ):
                    raise ValueError
                points.append(point)
        box = (
            min(p[0] for p in points) / width,
            min(p[1] for p in points) / height,
            max(p[0] for p in points) / width,
            max(p[1] for p in points) / height,
        )
        if not valid_box(box):
            raise ValueError
        return Detection(target, box, score)
    except (ValueError, KeyError, TypeError, ZeroDivisionError):
        raise DetectionBoxError("Tọa độ đồ vật không hợp lệ để cắt ảnh.") from None
