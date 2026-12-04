import io
import warnings
import wave

from fastapi import HTTPException
from PIL import Image, UnidentifiedImageError

from hina.model_api.settings import ModelSettings


# Giải mã ảnh có giới hạn pixel; lỗi file đầu vào trả HTTP 422.
def validate_image(data: bytes, settings: ModelSettings) -> None:
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("error", Image.DecompressionBombWarning)
            with Image.open(io.BytesIO(data)) as image:
                if image.format not in {"JPEG", "PNG", "WEBP"}:
                    raise ValueError("Chỉ nhận ảnh JPEG, PNG hoặc WebP.")
                if image.width * image.height > settings.max_image_pixels:
                    raise ValueError("Kích thước ảnh vượt giới hạn cho phép.")
                image.verify()
            with Image.open(io.BytesIO(data)) as image:
                image.load()
    except (
        UnidentifiedImageError,
        OSError,
        ValueError,
        SyntaxError,
        Image.DecompressionBombError,
        Image.DecompressionBombWarning,
    ) as exc:
        raise HTTPException(422, "Ảnh bị lỗi hoặc vượt giới hạn cho phép.") from exc


# Chỉ nhận WAV PCM16 mono 16 kHz đầy đủ, trong thời lượng cấu hình.
def validate_audio(data: bytes, settings: ModelSettings) -> None:
    try:
        with wave.open(io.BytesIO(data), "rb") as wav:
            frames = wav.getnframes()
            if (wav.getnchannels(), wav.getsampwidth(), wav.getframerate()) != (1, 2, 16000):
                raise ValueError("Cần âm thanh WAV PCM16 một kênh, 16 kHz.")
            if not 0 < frames <= 16000 * settings.max_audio_seconds:
                raise ValueError("Thời lượng âm thanh vượt giới hạn cho phép.")
            if len(wav.readframes(frames)) != frames * 2:
                raise ValueError("Tệp WAV chưa đầy đủ.")
    except (wave.Error, EOFError, ValueError) as exc:
        raise HTTPException(
            422, "Cần tệp WAV PCM16 một kênh, 16 kHz, đầy đủ và không vượt thời lượng cho phép."
        ) from exc
