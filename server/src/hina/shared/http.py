import asyncio
import json

import httpx


class ApiUnavailable(Exception):
    pass


class ApiInvalidResult(Exception):
    pass


class ApiTimeout(Exception):
    pass


# Đọc JSON có giới hạn, không theo redirect mang theo khóa và không lộ lỗi nhà cung cấp.
async def post_json(
    http: httpx.AsyncClient,
    url: str,
    *,
    headers: dict[str, str],
    payload: dict | None = None,
    content: bytes | None = None,
    timeout_s: float,
    max_response_bytes: int = 8 * 1024 * 1024,
) -> dict:
    try:
        async with asyncio.timeout(timeout_s):
            async with http.stream(
                "POST",
                url,
                headers=headers,
                timeout=timeout_s,
                follow_redirects=False,
                **({"json": payload} if payload is not None else {"content": content}),
            ) as response:
                if response.status_code != 200:
                    status = response.status_code
                    raise ApiUnavailable(f"Dịch vụ chưa sẵn sàng (HTTP {status}).")
                data = bytearray()
                async for chunk in response.aiter_bytes():
                    if len(data) + len(chunk) > max_response_bytes:
                        raise ApiInvalidResult("Kết quả trả về vượt giới hạn dung lượng.")
                    data.extend(chunk)
                body = json.loads(data)
                if not isinstance(body, dict):
                    raise ApiInvalidResult("Kết quả trả về không đúng cấu trúc.")
                return body
    except (TimeoutError, httpx.TimeoutException):
        raise ApiTimeout("Dịch vụ phản hồi quá thời gian chờ.") from None
    except httpx.HTTPError:
        raise ApiUnavailable("Không thể kết nối dịch vụ xử lý.") from None
    except (ValueError, UnicodeError):
        raise ApiInvalidResult("Kết quả trả về không đúng cấu trúc.") from None
