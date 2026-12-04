from collections.abc import AsyncIterator
from contextlib import asynccontextmanager

import httpx
from fastapi import FastAPI

from hina.ai.registry import build_services
from hina.config import Settings
from hina.container import Container
from hina.debug import DebugLog
from hina.errors import install_error_handlers
from hina.gateway import api, debug_view, ws
from hina.orchestrator.router import Orchestrator
from hina.session.store import InMemoryStore

# Trần cho từng request HTTP ra ngoài; thời gian tổng cho TTS do Orchestrator giới hạn.
HTTP_TIMEOUT_S = 30.0


# Mở kết nối HTTP dùng chung và khởi tạo các dịch vụ của gateway.
@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncIterator[None]:
    settings = Settings()  # thiếu HINA_JWT_SECRET thì dừng ngay tại đây
    async with httpx.AsyncClient(timeout=HTTP_TIMEOUT_S) as http:
        ai = build_services(settings, http)
        orchestrator = Orchestrator(
            ai,
            tts_timeout_s=settings.tts_timeout_s,
            vlm_timeout_s=settings.vlm_timeout_s,
            stage_timeout_s=settings.stage_timeout_s,
            max_read_boxes=settings.max_read_boxes,
            min_box_confidence=settings.min_box_confidence,
            object_aliases=settings.object_aliases,
            tts_max_chars=settings.tts_max_chars,
            min_audio_db=settings.min_audio_db,
        )
        debug = DebugLog(settings.debug)
        store = InMemoryStore(settings.jwt_ttl_s, settings.max_sessions)
        app.state.container = Container(settings, store, ai, orchestrator, debug)
        yield


# Tạo ứng dụng và đăng ký các tuyến API.
def create_app() -> FastAPI:
    app = FastAPI(title="Hina", lifespan=lifespan)
    install_error_handlers(app)
    app.include_router(api.router)
    app.include_router(ws.router)
    app.include_router(debug_view.router)  # 404 nếu HINA_DEBUG không bật
    return app


app = create_app()
