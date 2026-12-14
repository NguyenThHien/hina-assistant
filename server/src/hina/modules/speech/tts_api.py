import asyncio
import io
import struct
import wave

import httpx


class TtsError(ValueError):
    # Lỗi tạo giọng nói an toàn để hiển thị cho người dùng.
    pass


MAX_AUDIO_BYTES = 5 * 1024 * 1024


# Chỉ nhận tệp WAV PCM16 hoàn chỉnh, có ít nhất một khung âm thanh.
def validate_tts_audio(audio: bytes) -> None:
    try:
        if not 44 <= len(audio) <= MAX_AUDIO_BYTES:
            raise ValueError
        if audio[:4] != b"RIFF" or audio[8:12] != b"WAVE":
            raise ValueError
        if struct.unpack_from("<I", audio, 4)[0] != len(audio) - 8:
            raise ValueError
        # wave có thể bỏ qua các chunk bị cắt; kiểm tra toàn bộ ranh giới RIFF trước khi giải mã.
        offset, data_size, block_align = 12, None, None
        while offset < len(audio):
            if offset + 8 > len(audio):
                raise ValueError
            size = struct.unpack_from("<I", audio, offset + 4)[0]
            kind = audio[offset : offset + 4]
            if kind == b"fmt ":
                if size < 16 or block_align is not None:
                    raise ValueError
                codec, channels, rate, byte_rate, block_align, bits = struct.unpack_from(
                    "<HHIIHH", audio, offset + 8
                )
                if codec != 1 or bits != 16 or block_align != channels * 2 or byte_rate != rate * block_align:
                    raise ValueError
            elif kind == b"data":
                if data_size is not None:
                    raise ValueError
                data_size = size
            offset += 8 + size + (size % 2)
            if offset > len(audio):
                raise ValueError
        if not block_align or data_size is None or data_size % block_align:
            raise ValueError
        with wave.open(io.BytesIO(audio), "rb") as wav:
            channels, width, rate, frames, compression, _ = wav.getparams()
            if channels not in (1, 2) or width != 2 or not 8000 <= rate <= 192000:
                raise ValueError
            if compression != "NONE" or frames <= 0:
                raise ValueError
            if len(wav.readframes(frames)) != frames * channels * width:
                raise ValueError
    except (ValueError, EOFError, wave.Error, struct.error) as exc:
        raise TtsError("Âm thanh trả về không hợp lệ hoặc chưa đầy đủ.") from exc


MAX_TEXT_CHARS = 1000
TTS_TIMEOUT_S = 3.0


class TtsApi:
    # Dùng cấu hình giọng nói riêng và kết nối HTTP dùng chung.
    def __init__(
        self,
        http: httpx.AsyncClient,
        base_url: str,
        api_key: str,
        model: str,
        voice_id: str,
        timeout_s: float | None = None,
        max_text_chars: int = MAX_TEXT_CHARS,
    ) -> None:
        self._http = http
        self._url = f"{base_url.rstrip('/')}/v1/openai/audio/speech"
        self._key, self._model, self._voice = api_key, model, voice_id
        self._timeout = TTS_TIMEOUT_S if timeout_s is None else timeout_s
        self._max_text_chars = max_text_chars

    # Giới hạn toàn bộ yêu cầu và xác thực WAV trước khi trả âm thanh.
    async def synthesize(self, text: str) -> bytes:
        if not isinstance(text, str) or not text.strip() or len(text) > self._max_text_chars:
            raise TtsError("Văn bản cần đọc rỗng hoặc vượt giới hạn đã cấu hình.")
        try:
            async with asyncio.timeout(self._timeout):
                async with self._http.stream(
                    "POST",
                    self._url,
                    headers={"Authorization": f"Bearer {self._key}"},
                    json={
                        "model": self._model,
                        "input": text,
                        "voice": self._voice,
                        "response_format": "wav",
                    },
                    timeout=self._timeout,
                    follow_redirects=False,
                ) as response:
                    if response.status_code != 200:
                        raise TtsError("Dịch vụ tạo giọng nói chưa sẵn sàng.")
                    length = response.headers.get("content-length")
                    if length is not None and (not length.isdecimal() or int(length) > MAX_AUDIO_BYTES):
                        raise TtsError("Âm thanh trả về vượt giới hạn dung lượng.")
                    output = bytearray()
                    async for chunk in response.aiter_bytes():
                        if len(output) + len(chunk) > MAX_AUDIO_BYTES:
                            raise TtsError("Âm thanh trả về vượt giới hạn dung lượng.")
                        output.extend(chunk)
                    audio = bytes(output)
                    validate_tts_audio(audio)
                    return audio
        except TimeoutError:
            raise TtsError("Dịch vụ tạo giọng nói phản hồi quá thời gian chờ.") from None
        except httpx.HTTPError:
            raise TtsError("Không thể kết nối dịch vụ tạo giọng nói.") from None
