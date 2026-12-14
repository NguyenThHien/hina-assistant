import asyncio
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager

import httpx
from fastapi import FastAPI

from hina.core.container import Container
from hina.core.errors import install_error_handlers
from hina.core.services import build_services
from hina.core.settings import Settings
from hina.modules.debug import controller as debug_routes
from hina.modules.debug.model import DebugLog
from hina.modules.request.service import RequestPipeline
from hina.modules.session import controller as websocket_endpoint
from hina.modules.session import routes as http_routes
from hina.modules.session.model import InMemoryStore, cleanup_sessions


# Mở kết nối HTTP dùng chung và khởi tạo các dịch vụ của gateway.
@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncIterator[None]:
    settings = Settings()  # thiếu HINA_JWT_SECRET thì dừng ngay tại đây
    # Giữ kết nối giữa hai lượt hỏi; mặc định 5s khiến lượt sau phải bắt tay TLS lại (~0,5s).
    limits = httpx.Limits(max_connections=100, max_keepalive_connections=20, keepalive_expiry=60)
    async with httpx.AsyncClient(timeout=settings.stage_timeout_s, limits=limits) as http:
        ai = build_services(settings, http)
        pipeline = RequestPipeline(ai, limits=settings)
        debug = DebugLog(settings.debug)
        store = InMemoryStore(settings.jwt_ttl_s, settings.max_sessions, settings.session_interruption_ttl_s)
        app.state.container = Container(settings, store, ai, pipeline, debug)
        cleanup = asyncio.create_task(cleanup_sessions(store, settings.session_cleanup_interval_s))
        try:
            yield
        finally:
            cleanup.cancel()
            await asyncio.gather(cleanup, return_exceptions=True)


# Tạo ứng dụng và đăng ký các tuyến API.
def create_app() -> FastAPI:
    app = FastAPI(title="Hina", lifespan=lifespan)
    install_error_handlers(app)
    app.include_router(http_routes.router)
    app.include_router(websocket_endpoint.router)
    app.include_router(debug_routes.router)  # 404 nếu HINA_DEBUG không bật
    return app


app = create_app()
