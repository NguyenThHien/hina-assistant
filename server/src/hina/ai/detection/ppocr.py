import httpx

from hina.ai.base import Detection
from hina.ai.http_api import post_model, scale_box


# Phát hiện vùng chữ và đổi tọa độ pixel sang vùng bao chuẩn hóa.
class PpocrTextDetector:
    # Thiết lập endpoint phát hiện chữ, khóa API và hạn chờ.
    def __init__(self, http: httpx.AsyncClient, base_url: str, api_key: str, timeout_s: float) -> None:
        self._http, self._key, self._timeout = http, api_key, timeout_s
        self._url = f"{base_url.rstrip('/')}/detect"

    # Phát hiện vùng chữ và chuẩn hóa tọa độ vùng bao.
    async def detect(self, image: bytes) -> list[Detection]:
        res = await post_model(
            self._http,
            self._url,
            self._key,
            timeout=self._timeout,
            files={"file": ("frame.jpg", image, "image/jpeg")},
        )
        data = res.json()
        w, h = data["width"], data["height"]
        out = []
        for b in data["boxes"]:
            xs = [p[0] for p in b["polygon"]]
            ys = [p[1] for p in b["polygon"]]
            out.append(Detection("text", scale_box(min(xs), min(ys), max(xs), max(ys), w, h), b["score"]))
        return out
