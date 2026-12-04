import logging
import math

import httpx

from hina.ai.base import Intent, NluResult

log = logging.getLogger(__name__)

MAX_TEXT_CHARS = 500  # API trả 422 nếu dài hơn, nên cắt trước khi gửi


# Kiểm tra hợp đồng NLU và giữ JSON gốc để đối chiếu trên màn theo dõi.
def decode_prediction(data: object) -> NluResult:
    if not isinstance(data, dict) or type(data.get("label_id")) is not int:
        raise ValueError("Phản hồi NLU thiếu mã ý định hợp lệ.")
    intent = Intent(data["label_id"])
    if data.get("label") != intent.name:
        raise ValueError("Tên và mã ý định NLU không khớp.")
    confidence = data.get("confidence")
    if confidence is not None and (
        type(confidence) not in (float, int) or not math.isfinite(confidence) or not 0 <= confidence <= 1
    ):
        raise ValueError("Độ tin cậy NLU không hợp lệ.")
    target = data.get("target_obj")
    if target is not None and (not isinstance(target, str) or len(target) > MAX_TEXT_CHARS):
        raise ValueError("Tên vật cần tìm không hợp lệ.")
    truncated = data.get("truncated", False)
    if type(truncated) is not bool:
        raise ValueError("Trạng thái cắt câu NLU không hợp lệ.")
    if truncated:
        return NluResult(Intent.UNKNOWN, error="nlu_truncated", details=data)
    return NluResult(intent, target_obj=target.strip() or None if target is not None else None, details=data)


# Gọi API NLU từ xa, trả UNKNOWN khi dữ liệu không hợp lệ hoặc dịch vụ lỗi.
class HttpNLU:
    # Thiết lập URL NLU có sẵn và hạn chờ phản hồi.
    def __init__(self, http: httpx.AsyncClient, base_url: str, timeout_s: float = 5) -> None:
        self._http = http
        self._url = f"{base_url.rstrip('/')}/v1/predict"
        self._timeout_s = timeout_s

    # Lấy ý định và tên vật từ phản hồi NLU hợp lệ.
    async def parse(self, text: str) -> NluResult:
        t = text.strip()
        if not t:
            return NluResult(Intent.UNKNOWN)
        if len(t) > MAX_TEXT_CHARS:
            return NluResult(Intent.UNKNOWN, error="nlu_truncated")
        status = None
        try:
            resp = await self._http.post(self._url, json={"text": t}, timeout=self._timeout_s)
            status = resp.status_code
            resp.raise_for_status()
            return decode_prediction(resp.json())
        except (httpx.HTTPError, ValueError, KeyError, TypeError) as error:
            # Không ghi câu nói và tên vật của người dùng vào nhật ký vận hành.
            log.warning("NLU gián đoạn hoặc trả dữ liệu không hợp lệ.")
            return NluResult(
                Intent.UNKNOWN,
                error="nlu_unavailable",
                details={
                    "http_status": status,
                    "error": type(error).__name__,
                },
            )
