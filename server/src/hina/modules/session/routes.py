from fastapi import APIRouter, Header, HTTPException, Request, Response
from pydantic import BaseModel, Field

from hina.core.limits import ProcessingLimits
from hina.modules.session.auth import AuthError, bearer, issue, verify
from hina.modules.session.model import TERMINAL

router = APIRouter()


class SessionConfig(BaseModel):
    safety_enabled: bool = True


class SessionIn(BaseModel):
    request_id: str = Field(min_length=1, max_length=128)
    config: SessionConfig = Field(default_factory=SessionConfig)


# Chỉ trả cấu hình công khai dùng chung cho App.
def client_policy(container):
    return {name: getattr(container.settings, name) for name in ProcessingLimits.model_fields}


# Xác thực token theo đúng phiên đích.
def authorize(container, session_id, authorization):
    try:
        sid = verify(bearer(authorization), container.settings.jwt_secret)
    except AuthError:
        raise HTTPException(401, "Phiên không hợp lệ hoặc đã hết hạn.") from None
    if sid != session_id:
        raise HTTPException(403, "Token không thuộc phiên được yêu cầu.")


# Trả trạng thái hoạt động của máy chủ.
@router.get("/health")
async def health():
    return {"status": "ok"}


# Chưa có ảnh nên không nói gì về cảnh báo; SESSION_ACTIVE mới trả lời việc đó.
@router.get("/readiness")
async def readiness(request: Request):
    c = request.app.state.container
    return {
        "ready": c.store.accepting,
        "accepting_sessions": c.store.accepting,
        "client_policy": client_policy(c),
    }


# Tạo phiên có mã yêu cầu để gửi lại an toàn khi mất phản hồi HTTP.
@router.post("/sessions", status_code=201)
async def create_session(request: Request, body: SessionIn | None = None):
    c = request.app.state.container
    try:
        session = c.store.create(
            body.request_id if body else None,
            body.config.model_dump() if body else {"safety_enabled": c.settings.safety_enabled},
        )
    except ValueError:
        raise HTTPException(409, "Mã yêu cầu đã dùng với cấu hình khác.") from None
    except OverflowError:
        raise HTTPException(503, "Máy chủ đang bận, bạn thử lại sau nhé.") from None
    if session.token is None:
        session.token = issue(session.id, c.settings.jwt_secret, c.settings.jwt_ttl_s)
    return {
        "session_id": session.id,
        "token": session.token,
        "expires_in": c.settings.jwt_ttl_s,
        "state": session.state,
        "config": session.config,
        "safety_enabled": session.config["safety_enabled"],
        "safety_available": session.safety_available,
        "client_policy": client_policy(c),
    }


# Cho phép App xác nhận trạng thái khi mất thông báo kích hoạt.
@router.get("/sessions/{session_id}")
async def get_session(session_id: str, request: Request, authorization: str | None = Header(default=None)):
    c = request.app.state.container
    authorize(c, session_id, authorization)
    session = c.store.inspect(session_id)
    if session is None:
        raise HTTPException(404, "Không tìm thấy phiên.")
    if session.state in TERMINAL:
        raise HTTPException(410, "Phiên không còn hiệu lực.")
    if session.resource is not None and session.resource.lifecycle.current():
        return session.resource.lifecycle.status("SESSION_STATUS")
    return {
        "session_id": session.id,
        "state": session.state,
        "connection_id": session.connection_id,
        "safety_enabled": session.config["safety_enabled"],
        "safety_available": session.safety_available,
    }


# Kết thúc tức thì rồi thu hồi các tác vụ trước khi trả xác nhận.
@router.delete("/sessions/{session_id}", status_code=204)
async def delete_session(session_id: str, request: Request, authorization: str | None = Header(default=None)):
    c = request.app.state.container
    authorize(c, session_id, authorization)
    session = c.store.get(session_id)
    c.store.delete(session_id)
    if session and session.resource:
        await session.resource.close()
    return Response(status_code=204)
