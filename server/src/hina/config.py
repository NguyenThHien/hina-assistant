from pydantic import Field, SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict


# Đọc tham số và bí mật của server từ .env.
class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="HINA_", env_file=".env", extra="ignore")

    # Khóa quá ngắn hoặc thiếu sẽ ngăn server khởi động.
    jwt_secret: str = Field(min_length=32)
    jwt_ttl_s: int = Field(default=7200, gt=0)
    max_sessions: int = Field(default=64, gt=0)
    stage_timeout_s: float = Field(default=40, gt=0)
    request_timeout_s: float = Field(default=110, gt=0)
    socket_idle_timeout_s: float = Field(default=20, gt=0)
    max_audio_seconds: float = Field(default=10, gt=0, le=10)
    min_audio_db: float = Field(default=-55, ge=-96, le=-10)
    image_max_side: int = Field(default=1280, ge=320, le=2048)
    max_read_boxes: int = Field(default=64, gt=0, le=256)
    min_box_confidence: float = Field(default=0.5, ge=0, le=1)
    object_aliases: dict[str, str] = Field(default_factory=dict)
    safety_frame_timeout_s: float = Field(default=5, gt=0)
    safety_clear_frames: int = Field(default=3, gt=0)
    safety_min_confidence: float = Field(default=0.35, ge=0, le=1)
    model_api_key: SecretStr = Field(min_length=1)

    # Dịch vụ pretrained chạy local; Docker Compose ghi đè bằng tên container.
    phowhisper_url: str = "http://127.0.0.1:8001"
    ppocr_url: str = "http://127.0.0.1:8002"
    vietocr_url: str = "http://127.0.0.1:8003"
    target_detector_url: str = "http://127.0.0.1:8004"
    smolvlm_url: str = "http://127.0.0.1:8005"
    mms_url: str = "http://127.0.0.1:8006"
    yolo_url: str = "http://127.0.0.1:8007"

    # Hạn chờ và ngưỡng xử lý của các adapter.
    asr_timeout_s: float = 30
    ocr_timeout_s: float = 10  # dùng cho cả ppocr và vietocr
    yolo_conf: float = 0.35
    detector_timeout_s: float = 5
    smolvlm_max_tokens: int = 48

    # NLU dùng API có sẵn, không nạp model trong gateway.
    nlu_url: str = "https://nlu.frshdrp.vn"
    nlu_timeout_s: float = 5

    tts_timeout_s: float = 20
    tts_max_chars: int = Field(default=1000, gt=0, le=1000)

    vlm_timeout_s: float = 90

    # Chỉ bật trang gỡ lỗi trong môi trường phát triển riêng.
    debug: bool = False
