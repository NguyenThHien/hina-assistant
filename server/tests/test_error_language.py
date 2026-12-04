# Kiểm tra lỗi HTTP tự sinh cũng được trả bằng tiếng Việt.

from fastapi import FastAPI
from fastapi.testclient import TestClient

from hina.errors import install_error_handlers
from hina.model_api.main import create_app
from hina.model_api.settings import ModelSettings


def test_unexpected_error_is_vietnamese_and_does_not_expose_details():
    app = FastAPI()
    install_error_handlers(app)

    @app.get("/failure")
    def failure():
        raise RuntimeError("private upstream secret")

    with TestClient(app, raise_server_exceptions=False) as http:
        response = http.get("/failure")
    assert response.status_code == 500
    assert response.json() == {"detail": "Có lỗi khi xử lý yêu cầu, bạn thử lại nhé."}


def test_unknown_gateway_route_is_vietnamese(client):
    assert client.get("/khong-ton-tai").json() == {"detail": "Không tìm thấy địa chỉ yêu cầu."}


def test_framework_validation_error_is_vietnamese(client):
    invalid_query = client.get("/debug/events?after=khong-phai-so")
    assert invalid_query.status_code == 422
    assert invalid_query.json() == {"detail": "Dữ liệu gửi lên không hợp lệ."}
    response = client.delete("/sessions/s1", headers={"Authorization": "bad"})
    assert response.status_code == 401
    assert response.json() == {"detail": "Phiên không hợp lệ hoặc đã hết hạn."}


def test_model_multipart_parser_error_is_vietnamese():
    settings = ModelSettings(_env_file=None, api_key="test", warmup_on_start=False)
    with TestClient(create_app(settings)) as http:
        response = http.post(
            "/transcribe",
            headers={"X-API-Key": "test", "Content-Type": "multipart/form-data"},
            content=b"broken",
        )
    assert response.status_code == 400
    assert response.json() == {"detail": "Yêu cầu không hợp lệ."}
