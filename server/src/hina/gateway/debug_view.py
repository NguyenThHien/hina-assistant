# Trang gỡ lỗi chứa ảnh và câu nói, chỉ bật khi phát triển và không mở công khai.

import time
from dataclasses import asdict
from pathlib import Path

from fastapi import APIRouter, HTTPException, Request, Response
from fastapi.responses import HTMLResponse
from pydantic import BaseModel, Field

from hina.debug import DebugLog

router = APIRouter(prefix="/debug", include_in_schema=False)
_PAGE = (Path(__file__).parent / "debug.html").read_text(encoding="utf-8")


# Lấy nhật ký khi chế độ gỡ lỗi được bật.
def _log(request: Request) -> DebugLog:
    log: DebugLog = request.app.state.container.debug
    if (
        not log.enabled
        or request.client is None
        or request.client.host not in {"127.0.0.1", "::1", "testclient"}
    ):
        raise HTTPException(404, "Không tìm thấy nội dung.")
    return log


# Hiển thị trang theo dõi gỡ lỗi.
@router.get("")
async def page(request: Request) -> HTMLResponse:
    _log(request)
    return HTMLResponse(_PAGE)


# Lấy sự kiện mới và danh sách phiên.
@router.get("/events")
async def events(request: Request, after: int = 0) -> dict:
    log = _log(request)
    return {"events": log.events(after), "sessions": log.sessions(), "last_seq": log.sequence}


# Trả ảnh mới nhất của phiên, không lưu bộ nhớ đệm.
@router.get("/frame/{sid}")
async def frame(sid: str, request: Request, rid: int | None = None) -> Response:
    jpeg = _log(request).latest_frame(sid, rid)
    if jpeg is None:
        raise HTTPException(404, "Không tìm thấy nội dung.")
    return Response(jpeg, media_type="image/jpeg", headers={"Cache-Control": "no-store"})


# Phát bản thu đầu vào mới nhất, không ghi file hoặc lưu bộ nhớ đệm trình duyệt.
@router.get("/audio/{sid}/{rid}")
async def audio(sid: str, rid: int, request: Request) -> Response:
    data = _log(request).latest_audio(sid, rid)
    if data is None:
        raise HTTPException(404, "Không tìm thấy bản thu.")
    return Response(data, media_type="audio/wav", headers={"Cache-Control": "no-store"})


class NluInput(BaseModel):
    text: str = Field(min_length=1, max_length=500)


# Gọi NLU thật từ câu gõ tay để phân biệt lỗi hiểu yêu cầu với lỗi nhận dạng giọng nói.
@router.post("/nlu")
async def nlu(body: NluInput, request: Request) -> dict:
    log = _log(request)
    started = time.perf_counter()
    result = await request.app.state.container.ai.nlu.parse(body.text)
    output = {
        "input": body.text,
        "output": asdict(result),
        "ms": round((time.perf_counter() - started) * 1000),
    }
    log.add("nlu-manual", None, "nlu", status="completed", **output)
    return output
