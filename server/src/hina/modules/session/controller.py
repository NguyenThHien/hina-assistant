import asyncio

from anyio import CancelScope
from fastapi import APIRouter, WebSocket
from starlette.websockets import WebSocketDisconnect

from hina.core.container import Container
from hina.modules.session.auth import AuthError, bearer, verify
from hina.modules.session.connection import SessionConnection
from hina.modules.session.view import Outbox

router = APIRouter()
WS_POLICY_VIOLATION = 1008
WS_NORMAL_CLOSURE = 1000


# Xác thực kết nối và thu hồi tác vụ khi phiên kết thúc.
@router.websocket("/ws")
async def ws_endpoint(ws: WebSocket) -> None:
    c: Container = ws.app.state.container
    try:
        token = bearer(ws.headers.get("authorization"))
        sid = verify(token, c.settings.jwt_secret)
        session = c.store.get(sid)
        if session is None:
            raise AuthError("Không tìm thấy phiên.")
    except AuthError:
        await ws.close(code=WS_POLICY_VIOLATION)
        return
    old_resource = session.resource
    connection_id = c.store.connect(sid)

    # Kiểm tra lại sau mỗi điểm chờ vì phiên có thể vừa kết thúc hoặc đổi socket.
    def current():
        return c.store.get(sid) is session and session.connection_id == connection_id

    if old_resource is not None:
        await old_resource.close()
    if not current():
        await ws.close(code=WS_POLICY_VIOLATION)
        return
    await ws.accept()
    if not current():
        await ws.close(code=WS_POLICY_VIOLATION)
        return
    c.debug.add(sid, None, "connect")
    out = Outbox(
        ws,
        lambda obj: c.debug.add(sid, obj.get("request_id"), f"send:{obj.get('type')}", **obj),
        lambda rid, size: c.debug.add(sid, rid, "send:tts", bytes=size),
    )
    connection = SessionConnection(c, out, sid, connection_id)
    session.resource = connection
    await out.json(connection.lifecycle.status("SESSION_CONNECTED"))
    safety_task = asyncio.create_task(connection.safety.run())
    revoked_task = asyncio.create_task(session.ended.wait())
    replaced_task = asyncio.create_task(session.replaced.wait())
    receive_task: asyncio.Task | None = None
    close_reason = "client_disconnected"
    try:
        while not connection.ended:
            receive_task = asyncio.create_task(ws.receive())
            done, _ = await asyncio.wait(
                {receive_task, revoked_task, replaced_task},
                timeout=c.settings.socket_idle_timeout_s,
                return_when=asyncio.FIRST_COMPLETED,
            )
            if revoked_task in done or replaced_task in done:
                close_reason = "session_deleted"
                await out.close(WS_NORMAL_CLOSURE)
                break
            if not done:
                close_reason = "heartbeat_timeout"
                await out.json(
                    {"type": "error", "code": "CONNECTION_IDLE", "message": "Kết nối bị gián đoạn."}
                )
                await out.close(WS_POLICY_VIOLATION)
                break
            message = receive_task.result()
            if message["type"] == "websocket.disconnect":
                break
            try:
                verify(token, c.settings.jwt_secret)
                if not current():
                    raise AuthError("Phiên đã kết thúc.")
            except AuthError:
                close_reason = "session_expired"
                await out.close(WS_POLICY_VIOLATION)
                break
            if message.get("bytes") is not None:
                await connection.binary(message["bytes"])
            elif message.get("text") is not None:
                await connection.control(message["text"])
        if connection.ended:
            close_reason = "confirmed"
    except (WebSocketDisconnect, RuntimeError):
        close_reason = "socket_closed"
    finally:
        # Thu hồi phiên trước khi chờ để tránh tác vụ dọn dẹp bị hủy lúc tắt ASGI.
        connection.ended = True
        connection.frames.clear()
        c.store.interrupt(sid, connection_id)
        c.debug.add(sid, None, "disconnect", reason=close_reason)
        c.debug.forget(sid)
        tasks = [safety_task, revoked_task, replaced_task]
        if receive_task is not None:
            tasks.append(receive_task)
        for task in tasks:
            task.cancel()
        # ASGI có thể hủy phạm vi trong lúc chờ; vẫn để tác vụ con dọn dẹp xong.
        with CancelScope(shield=True):
            await connection.close()
            await asyncio.gather(*tasks, return_exceptions=True)
