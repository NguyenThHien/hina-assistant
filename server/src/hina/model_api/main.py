import logging
import secrets
from contextlib import asynccontextmanager

from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse, Response
from pydantic import BaseModel, Field, ValidationError
from starlette.datastructures import UploadFile

from hina.errors import install_error_handlers
from hina.model_api.inputs import validate_audio, validate_image
from hina.model_api.settings import ModelSettings
from hina.model_api.worker import ModelWorker

log = logging.getLogger(__name__)


# Giới hạn văn bản trước khi tạo âm thanh TTS.
class Speech(BaseModel):
    text: str = Field(min_length=1, max_length=1000, strict=True)


# Ngữ cảnh nạp model trước khi nhận kết nối HTTP.
class StartupRequest:
    # Chỉ hủy bước nạp model khi quá hạn hoặc ứng dụng dừng.
    async def is_disconnected(self) -> bool:
        return False


# Tạo API cho một loại model, dùng worker riêng để chạy và hủy suy luận.
def create_app(settings: ModelSettings | None = None) -> FastAPI:
    settings = settings or ModelSettings()
    worker = ModelWorker(settings)

    # Nạp model theo cấu hình; luôn dừng tiến trình khi đóng ứng dụng.
    @asynccontextmanager
    async def lifespan(app):
        try:
            if settings.warmup_on_start:
                if not settings.api_key.get_secret_value().strip():
                    raise RuntimeError("Cần cấu hình HINA_MODEL_API_KEY trước khi nạp mô hình.")
                await worker.run({"warmup": True}, StartupRequest())
            yield
        finally:
            worker.close()

    app = FastAPI(title=f"Hina {settings.kind} model", lifespan=lifespan)
    install_error_handlers(app)

    # Từ chối chạy mô hình khi thiếu khóa hoặc khóa không khớp.
    async def authorize(request: Request):
        key = settings.api_key.get_secret_value()
        if not key.strip():
            raise HTTPException(503, "Chưa cấu hình HINA_MODEL_API_KEY.")
        supplied = request.headers.get("X-API-Key", "").encode("utf-8")
        if not secrets.compare_digest(supplied, key.encode("utf-8")):
            raise HTTPException(401, "Khóa API không hợp lệ.")

    # Trả trạng thái sẵn sàng của tiến trình model.
    @app.get("/health")
    async def health():
        return JSONResponse(
            {"kind": settings.kind, "ready": worker.ready}, status_code=200 if worker.ready else 503
        )

    # Trả lỗi HTTP bằng tiếng Việt và giữ chi tiết kỹ thuật trong nhật ký.
    async def execute(payload, request):
        try:
            return await worker.run(payload, request)
        except HTTPException:
            raise
        except TimeoutError as exc:
            raise HTTPException(504, "Mô hình xử lý quá thời gian chờ.") from exc
        except Exception as exc:
            log.exception("Mô hình xử lý không thành công.")
            raise HTTPException(
                503, "Mô hình chưa sẵn sàng; hãy kiểm tra thư viện và nhật ký dịch vụ."
            ) from exc

    # Nạp trọng số chủ động, dùng cùng giới hạn timeout và hủy request.
    @app.post("/warmup", dependencies=[Depends(authorize)])
    async def warmup(request: Request):
        await execute({"warmup": True}, request)
        return {"ready": worker.ready}

    paths = {
        "asr": "/transcribe",
        "text": "/detect",
        "objects": "/detect",
        "ocr": "/recognize",
        "vlm": "/chat",
        "tts": "/tts",
    }

    # Kiểm tra dung lượng, định dạng và tham số trước khi gửi sang worker.
    @app.post(paths[settings.kind], dependencies=[Depends(authorize)])
    async def infer(request: Request):
        # Giới hạn toàn bộ dữ liệu trước khi phân tích tệp đính kèm.
        body = bytearray()
        async for chunk in request.stream():
            body.extend(chunk)
            if len(body) > settings.max_upload_bytes + 65536:
                raise HTTPException(413, "Yêu cầu gửi lên vượt giới hạn dung lượng.")
        request._body = bytes(body)
        if settings.kind == "tts":
            try:
                speech = Speech.model_validate_json(body)
            except ValidationError as exc:
                raise HTTPException(422, "Văn bản phải có từ 1 đến 1000 ký tự.") from exc
            if not speech.text.strip():
                raise HTTPException(422, "Văn bản không được để trống.")
            result = await execute({"text": speech.text}, request)
            return Response(result, media_type="audio/wav")
        async with request.form(max_files=1, max_fields=3) as form:
            upload = form.get("file")
            if not isinstance(upload, UploadFile):
                raise HTTPException(422, "Cần gửi kèm tệp dữ liệu.")
            data = await upload.read(settings.max_upload_bytes + 1)
            if len(data) > settings.max_upload_bytes:
                raise HTTPException(413, "Tệp gửi lên vượt giới hạn dung lượng.")
            payload = {}
            if settings.kind == "asr":
                validate_audio(data, settings)
                payload["audio"] = data
            else:
                validate_image(data, settings)
                payload["image"] = data
            try:
                if settings.kind == "objects":
                    conf = float(str(form.get("conf", "0.25")))
                    if not 0 <= conf <= 1:
                        raise ValueError
                    payload["conf"] = conf
                if settings.kind == "vlm":
                    prompt = str(form.get("prompt", "Describe this image briefly in one sentence."))
                    tokens = int(str(form.get("max_new_tokens", "64")))
                    if not prompt.strip() or len(prompt) > 2000 or not 1 <= tokens <= 256:
                        raise ValueError
                    payload.update(prompt=prompt, max_new_tokens=tokens)
            except ValueError as exc:
                raise HTTPException(422, "Tham số xử lý mô hình không hợp lệ.") from exc
        return await execute(payload, request)

    return app


app = create_app()
