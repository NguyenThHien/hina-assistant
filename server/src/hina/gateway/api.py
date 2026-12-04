from fastapi import APIRouter, Header, HTTPException, Request, Response
from pydantic import BaseModel

from hina.gateway.auth import AuthError, bearer, issue, verify

router = APIRouter()


class SessionOut(BaseModel):
    session_id: str
    token: str
    expires_in: int


# Trả trạng thái hoạt động của máy chủ.
@router.get("/health")
async def health() -> dict[str, str]:
    return {"status": "ok"}


# shortcut: phiên ẩn danh; thêm kiểm soát truy cập và quota trước khi mở dịch vụ công khai.
# Tạo phiên ẩn danh có giới hạn thời gian và số lượng.
@router.post("/sessions", status_code=201)
async def create_session(request: Request) -> SessionOut:
    c = request.app.state.container
    try:
        session = c.store.create()
    except OverflowError:
        raise HTTPException(503, "Máy chủ đang bận, bạn thử lại sau nhé.") from None
    token = issue(session.id, c.settings.jwt_secret, c.settings.jwt_ttl_s)
    return SessionOut(session_id=session.id, token=token, expires_in=c.settings.jwt_ttl_s)


# Xác thực và kết thúc phiên được yêu cầu.
@router.delete("/sessions/{session_id}", status_code=204)
async def delete_session(
    session_id: str, request: Request, authorization: str | None = Header(default=None)
) -> Response:
    c = request.app.state.container
    try:
        sid = verify(bearer(authorization), c.settings.jwt_secret)
    except AuthError:
        raise HTTPException(401, "Phiên không hợp lệ hoặc đã hết hạn.") from None
    if sid != session_id:
        raise HTTPException(403, "Token không thuộc phiên được yêu cầu.")
    c.store.delete(session_id)
    return Response(status_code=204)
