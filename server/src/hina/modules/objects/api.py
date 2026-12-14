import base64
import re
from dataclasses import dataclass

from hina.core.limits import ProcessingLimits
from hina.shared.geometry import Box
from hina.shared.http import ApiInvalidResult, ApiUnavailable, post_json
from hina.shared.validation import valid_confidence


class DetectionError(Exception):
    pass


class DetectionBoxError(DetectionError):
    pass


@dataclass(frozen=True)
class Detection:
    label: str
    box: Box
    confidence: float


class DetectionApi:
    # Một client dùng cho nhận diện chung hoặc Safety theo endpoint và model riêng.
    def __init__(
        self,
        http,
        api_key,
        base_url,
        model_id="coco/40",
        *,
        timeout_s: float | None = None,
        limits: ProcessingLimits | None = None,
    ):
        self._http, self._key, self._base, self._model = http, api_key, base_url, model_id
        self._limits = limits or ProcessingLimits()
        self._timeout = self._limits.detector_timeout_s if timeout_s is None else timeout_s

    # Gửi ảnh base64 theo hợp đồng REST Roboflow, không đưa khóa vào URL.
    async def detect(self, image: bytes, *, timeout_s: float | None = None) -> list[Detection]:
        if not self._key.strip() or not re.fullmatch(r"[A-Za-z0-9_-]+/[0-9]+", self._model):
            raise ApiUnavailable("Chưa cấu hình khóa hoặc model phát hiện đồ vật.")
        body = await post_json(
            self._http,
            self._base.rstrip("/") + "/" + self._model,
            headers={
                "Authorization": "Bearer " + self._key,
                "Content-Type": "application/x-www-form-urlencoded",
            },
            content=base64.b64encode(image),
            timeout_s=timeout_s or self._timeout,
            max_response_bytes=self._limits.api_max_response_bytes,
        )
        try:
            width, height = body["image"]["width"], body["image"]["height"]
            if type(width) is not int or type(height) is not int or min(width, height) <= 0:
                raise ValueError
            predictions = body["predictions"]
            if not isinstance(predictions, list) or len(predictions) > self._limits.max_detections:
                raise ValueError
            detections = []
            for item in predictions:
                label, score = item["class"], item["confidence"]
                x, y, w, h = (item[name] for name in ("x", "y", "width", "height"))
                if not isinstance(label, str) or not label.strip() or not valid_confidence(score):
                    raise ValueError
                if any(type(value) not in (int, float) for value in (x, y, w, h)):
                    raise ValueError
                box = ((x - w / 2) / width, (y - h / 2) / height, (x + w / 2) / width, (y + h / 2) / height)
                detections.append(Detection(label.strip(), box, score))
            return detections
        except (ValueError, KeyError, TypeError, ZeroDivisionError):
            raise ApiInvalidResult("Kết quả nhận diện đồ vật không đúng cấu trúc.") from None
