# Thông báo tiếng Việt dùng chung cho lỗi HTTP của gateway và model.

from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from starlette.exceptions import HTTPException

_MESSAGES = {
    400: "Yêu cầu không hợp lệ.",
    401: "Thông tin xác thực không hợp lệ.",
    403: "Bạn không có quyền thực hiện yêu cầu này.",
    404: "Không tìm thấy địa chỉ yêu cầu.",
    405: "Địa chỉ này không hỗ trợ thao tác đã gửi.",
    413: "Dữ liệu gửi lên vượt giới hạn cho phép.",
    422: "Dữ liệu gửi lên không hợp lệ.",
    429: "Hệ thống đang bận, bạn thử lại sau nhé.",
    499: "Thiết bị đã ngắt kết nối.",
    500: "Có lỗi khi xử lý yêu cầu, bạn thử lại nhé.",
    503: "Dịch vụ chưa sẵn sàng, bạn thử lại sau nhé.",
    504: "Xử lý quá thời gian chờ, bạn thử lại nhé.",
}


# Giữ thông báo tiếng Việt của ứng dụng và thay lỗi mặc định từ thư viện.
def install_error_handlers(app: FastAPI) -> None:

    # Không trả nguyên văn lỗi tiếng Anh do bộ phân tích HTTP sinh ra.
    @app.exception_handler(HTTPException)
    async def http_error(request: Request, error: HTTPException) -> JSONResponse:
        detail = error.detail
        if not isinstance(detail, str) or detail.isascii():
            detail = _MESSAGES.get(error.status_code, _MESSAGES[500])
        return JSONResponse({"detail": detail}, status_code=error.status_code, headers=error.headers)

    # Báo sai dữ liệu mà không phản chiếu nội dung riêng tư trong request.
    @app.exception_handler(RequestValidationError)
    async def validation_error(request: Request, error: RequestValidationError) -> JSONResponse:
        return JSONResponse({"detail": _MESSAGES[422]}, status_code=422)

    # Không lộ lỗi nội bộ khi một ngoại lệ chưa được xử lý đi tới biên HTTP.
    @app.exception_handler(Exception)
    async def unexpected_error(request: Request, error: Exception) -> JSONResponse:
        return JSONResponse({"detail": _MESSAGES[500]}, status_code=500)
