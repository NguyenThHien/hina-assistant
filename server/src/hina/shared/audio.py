# Chuẩn hóa âm thanh trước khi nhận dạng giọng nói.

import io
import wave

SAMPLE_RATE = 16000  # khớp RecordConfig ở mobile/lib/shared/audio/mic_vad.dart


# Kiểm tra dữ liệu và bọc PCM thành WAV trước khi gửi đến Deepgram.
def prepare_request_audio(audio: bytes, max_seconds: float = 10) -> bytes:
    if len(audio) > max_seconds * SAMPLE_RATE * 2 + 4096:
        raise ValueError("Dữ liệu âm thanh quá lớn.")
    validate_audio(audio, max_seconds)
    return prepare_audio(audio)


# Kiểm tra PCM16 đơn kênh 16 kHz và giới hạn thời lượng.
def validate_audio(audio: bytes, max_seconds: float = 10) -> None:
    if not audio:
        raise ValueError("Âm thanh rỗng.")
    if audio[:4] == b"RIFF":
        try:
            with wave.open(io.BytesIO(audio), "rb") as wav:
                if wav.getparams()[:3] != (1, 2, SAMPLE_RATE) or wav.getcomptype() != "NONE":
                    raise ValueError("Cần âm thanh PCM16 đơn kênh 16 kHz.")
                frames = wav.getnframes()
                if frames == 0 or frames / SAMPLE_RATE > max_seconds:
                    raise ValueError("Thời lượng âm thanh không hợp lệ.")
                if len(wav.readframes(frames)) != frames * 2:
                    raise ValueError("Dữ liệu WAV bị thiếu.")
        except (wave.Error, EOFError, RuntimeError) as error:
            raise ValueError("Dữ liệu WAV không hợp lệ.") from error
    elif len(audio) % 2 or len(audio) > SAMPLE_RATE * 2 * max_seconds:
        raise ValueError("Cần âm thanh PCM16 trong giới hạn thời lượng.")


# Bọc PCM16 thành WAV, giữ nguyên âm thanh đã có tiêu đề RIFF.
def prepare_audio(audio: bytes) -> bytes:
    if audio[:4] == b"RIFF":
        return audio
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SAMPLE_RATE)
        w.writeframes(audio[: len(audio) // 2 * 2])  # bỏ byte lẻ cuối nếu có
    return buf.getvalue()
