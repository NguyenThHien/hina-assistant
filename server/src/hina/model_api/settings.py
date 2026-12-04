from pathlib import Path
from typing import Literal

from pydantic import Field, SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict


# Đọc cấu hình và khóa bí mật HINA_MODEL_* từ môi trường hoặc .env.
class ModelSettings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="HINA_MODEL_", env_file=".env", extra="ignore")

    kind: Literal["asr", "text", "ocr", "objects", "vlm", "tts"] = "asr"
    api_key: SecretStr = SecretStr("")
    device: str = "cpu"
    cpu_threads: int = Field(default=2, ge=1, le=16)
    vlm_image_size: int = Field(default=512, ge=256, le=1024)
    warmup_on_start: bool = False
    cache_dir: Path = Path(".cache/hina-models")
    max_upload_bytes: int = Field(default=10 * 1024 * 1024, gt=0)
    max_image_pixels: int = Field(default=16_000_000, gt=0)
    max_audio_seconds: float = Field(default=10, gt=0, le=30)
    inference_timeout_s: float = Field(default=180, gt=0)
    asr_model: str = "vinai/PhoWhisper-tiny"
    text_model: str = "PP-OCRv5_mobile_det"
    paddle_mkldnn: bool = False  # Bật sau khi kiểm tra tương thích oneDNN trên máy triển khai.
    ocr_model: str = "vgg_seq2seq"
    objects_model: str = "yolo11n.pt"
    vlm_model: str = "HuggingFaceTB/SmolVLM-256M-Instruct"
    tts_model: str = "facebook/mms-tts-vie"
