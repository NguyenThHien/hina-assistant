from pydantic import Field, SecretStr

from hina.core.limits import ProcessingLimits


# Đọc tham số và bí mật của server từ .env.
class Settings(ProcessingLimits):
    # Khóa quá ngắn hoặc thiếu sẽ ngăn server khởi động.
    jwt_secret: str = Field(min_length=32)
    jwt_ttl_s: int = Field(default=7200, gt=0)
    max_sessions: int = Field(default=64, gt=0)
    socket_idle_timeout_s: float = Field(default=20, gt=0)
    deepgram_api_key: SecretStr = Field(min_length=1, validation_alias="DEEPGRAM_API_KEY")
    deepinfra_api_key: SecretStr = Field(min_length=1, validation_alias="DEEPINFRA_API_KEY")
    deepinfra_base_url: str = Field(default="https://api.deepinfra.com", validation_alias="BASE_URL")
    nlu_model: str = Field(min_length=1, validation_alias="NLU_MODEL")
    tts_model: str = Field(min_length=1, validation_alias="TTS_MODEL")
    tts_voice_id: SecretStr = Field(min_length=1, validation_alias="VOICE_ID")
    roboflow_api_key: SecretStr = Field(default=SecretStr(""), validation_alias="ROBOFLOW_API_KEY")
    detection_api_url: str = "https://serverless.roboflow.com"
    detection_model_id: str = "coco/40"
    safety_api_url: str = "https://serverless.roboflow.com"
    safety_model_id: str = "coco/40"
    image_model: str = Field(default="Qwen/Qwen3-VL-30B-A3B-Instruct", validation_alias="IMAGE_MODEL")
    # Để trống thì dùng NLU_MODEL; model này phải đọc được ảnh.
    ocr_model: str = ""

    # Chỉ bật trang gỡ lỗi trong môi trường phát triển riêng.
    debug: bool = False
