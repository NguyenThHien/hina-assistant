import io
import wave

import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient
from PIL import Image

from hina.model_api.inputs import validate_audio, validate_image
from hina.model_api.main import create_app
from hina.model_api.settings import ModelSettings


# Kiểm tra HTTP và dữ liệu đầu vào bằng worker thật, không gọi suy luận cho dữ liệu bị từ chối.
@pytest.fixture
def model_client():
    settings = ModelSettings(_env_file=None, api_key="test", warmup_on_start=False)
    with TestClient(create_app(settings)) as client:
        yield client


def test_health_is_unavailable_until_weights_are_loaded(model_client):
    response = model_client.get("/health")
    assert response.status_code == 503
    assert response.json()["ready"] is False


def test_authentication_rejects_missing_or_wrong_key(model_client):
    for headers in ({}, {"X-API-Key": "wrong"}):
        assert model_client.post("/transcribe", headers=headers).status_code == 401


def test_invalid_audio_is_rejected_before_loading_weights(model_client):
    response = model_client.post(
        "/transcribe", headers={"X-API-Key": "test"}, files={"file": ("audio.wav", b"invalid")}
    )
    assert response.status_code == 422
    assert model_client.get("/health").json()["ready"] is False


def test_audio_validator_accepts_complete_pcm_and_rejects_truncation():
    output = io.BytesIO()
    with wave.open(output, "wb") as audio:
        audio.setparams((1, 2, 16000, 0, "NONE", ""))
        audio.writeframes(b"\0\0" * 1600)
    settings = ModelSettings(_env_file=None)
    validate_audio(output.getvalue(), settings)
    with pytest.raises(HTTPException) as error:
        validate_audio(output.getvalue()[:-3], settings)
    assert error.value.status_code == 422


def test_image_validator_enforces_pixel_limit():
    output = io.BytesIO()
    Image.new("RGB", (12, 8)).save(output, "PNG")
    validate_image(output.getvalue(), ModelSettings(_env_file=None))
    with pytest.raises(HTTPException) as error:
        validate_image(output.getvalue(), ModelSettings(_env_file=None, max_image_pixels=90))
    assert error.value.status_code == 422


@pytest.mark.parametrize("text", ["", " " * 3, "x" * 1001, 123])
def test_tts_rejects_invalid_text_without_loading_weights(text):
    settings = ModelSettings(_env_file=None, kind="tts", api_key="test", warmup_on_start=False)
    with TestClient(create_app(settings)) as client:
        response = client.post("/tts", headers={"X-API-Key": "test"}, json={"text": text})
        assert response.status_code == 422
        assert client.get("/health").json()["ready"] is False
