# Gọi HTTP và chuẩn hóa tọa độ dùng chung cho các adapter model.

import httpx


# Gọi API mô hình và báo lỗi không kèm dữ liệu nhạy cảm.
async def post_model(
    http: httpx.AsyncClient, url: str, api_key: str, *, timeout: float, **kwargs
) -> httpx.Response:
    res = await http.post(url, headers={"X-API-Key": api_key}, timeout=timeout, **kwargs)
    if res.status_code != 200:
        raise RuntimeError(f"API mô hình trả mã HTTP {res.status_code}.")
    return res


# Đổi vùng bao pixel sang tọa độ chuẩn hóa trong khoảng 0–1.
def scale_box(x1: float, y1: float, x2: float, y2: float, width: float, height: float):

    # Giới hạn tọa độ trong khoảng 0–1.
    def clamp(v: float) -> float:
        return min(1.0, max(0.0, v))

    return (clamp(x1 / width), clamp(y1 / height), clamp(x2 / width), clamp(y2 / height))
