# Chuẩn hóa âm thanh trước khi nhận dạng giọng nói.

import io
import math
import sys
import wave
from array import array

SAMPLE_RATE = 16000  # khớp RecordConfig ở mobile/lib/voice/mic_vad.dart


# Đo bản thu thật để phát hiện im lặng và hiển thị thời lượng, mức thu trong màn log.
def audio_metrics(audio: bytes) -> dict:
    if audio[:4] == b"RIFF":
        with wave.open(io.BytesIO(audio), "rb") as wav:
            audio = wav.readframes(wav.getnframes())
    samples = array("h")
    samples.frombytes(audio)
    if sys.byteorder != "little":
        samples.byteswap()
    rms = math.sqrt(sum(sample * sample for sample in samples) / len(samples)) if samples else 0
    return {
        "duration_s": round(len(samples) / SAMPLE_RATE, 3),
        "rms_db": round(20 * math.log10(rms / 32768), 1) if rms else -96.0,
        "sample_rate": SAMPLE_RATE,
    }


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
        except (wave.Error, EOFError) as error:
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
