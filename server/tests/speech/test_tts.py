import asyncio
import io
import json
import struct
import wave

import httpx
import pytest

from hina.modules.speech.tts_api import TtsApi, TtsError, validate_tts_audio


# Tạo tệp WAV nhỏ để kiểm tra độc lập với dịch vụ bên ngoài.
def wav_audio(*, channels=1, width=2, rate=24000, frames=100):
    output = io.BytesIO()
    with wave.open(output, "wb") as audio:
        audio.setparams((channels, width, rate, 0, "NONE", ""))
        audio.writeframes(b"\x00" * frames * channels * width)
    return output.getvalue()


# Kiểm tra hợp đồng HTTP và dữ liệu WAV trả về nguyên vẹn.
def test_synthesis_requests_configured_voice_and_returns_complete_wav():
    audio = wav_audio()

    # Kiểm tra các trường cấu hình gửi đến dịch vụ.
    def handler(request):
        assert str(request.url) == "https://api.deepinfra.com/v1/openai/audio/speech"
        assert request.headers["Authorization"] == "Bearer private-key"
        assert json.loads(request.content) == {
            "model": "inworld-ai/realtime-tts-2",
            "voice": "private-voice",
            "input": "Xin chào.",
            "response_format": "wav",
        }
        return httpx.Response(200, content=audio)

    # Chạy bộ chuyển đổi thật với tầng mạng giả lập.
    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as http:
            return await TtsApi(
                http,
                "https://api.deepinfra.com/",
                "private-key",
                "inworld-ai/realtime-tts-2",
                "private-voice",
            ).synthesize("Xin chào.")

    assert asyncio.run(run()) == audio


@pytest.mark.parametrize("text", ["", "  ", "x" * 1001])
# Từ chối văn bản rỗng hoặc quá dài trước khi gửi đi.
def test_invalid_text_is_rejected_before_network(text):
    # Báo lỗi nếu văn bản không hợp lệ tới tầng mạng.
    def handler(request):
        pytest.fail("Invalid text reached upstream")

    # Xác nhận lỗi xác thực xuất hiện tại bộ chuyển đổi.
    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as http:
            with pytest.raises(TtsError):
                await TtsApi(http, "https://example.com", "key", "model", "voice").synthesize(text)

    asyncio.run(run())


@pytest.mark.parametrize(
    "response",
    [
        httpx.Response(401, text="private-key private-voice upstream error"),
        httpx.Response(200, content=b"RIFFinvalid"),
        httpx.Response(200, headers={"content-length": str(5 * 1024 * 1024 + 1)}),
    ],
)
# Không lộ thông tin dịch vụ và không gửi lại khi yêu cầu thất bại.
def test_upstream_failures_are_safe_and_never_retried(response):
    attempts = []

    # Ghi lại số lần gọi HTTP để phát hiện cơ chế thử lại.
    def handler(request):
        attempts.append(request)
        return response

    # Kiểm tra thông báo lỗi trả về không chứa dữ liệu bí mật.
    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as http:
            with pytest.raises(TtsError) as error:
                await TtsApi(http, "https://example.com", "private-key", "model", "private-voice").synthesize(
                    "Xin chào."
                )
            assert "private" not in str(error.value)
            assert "upstream" not in str(error.value)

    asyncio.run(run())
    assert len(attempts) == 1


# Hủy luồng chậm theo tổng thời gian chờ và đóng kết nối.
def test_total_deadline_cancels_slow_stream_and_closes_response(monkeypatch):
    from hina.modules.speech import tts_api as api

    monkeypatch.setattr(api, "TTS_TIMEOUT_S", 0.03)

    class SlowStream(httpx.AsyncByteStream):
        closed = False

        # Gửi từng đoạn nhỏ để thời gian chờ từng đoạn không đủ bảo vệ.
        async def __aiter__(self):
            while True:
                await asyncio.sleep(0.01)
                yield b"RIFF"

        # Ghi nhận tài nguyên đã được đóng sau khi hủy.
        async def aclose(self):
            self.closed = True

    stream = SlowStream()

    # Chạy luồng chậm với thời hạn rút ngắn cho kiểm thử.
    async def run():
        async with httpx.AsyncClient(
            transport=httpx.MockTransport(lambda request: httpx.Response(200, stream=stream))
        ) as http:
            with pytest.raises(TtsError):
                await TtsApi(http, "https://example.com", "key", "model", "voice").synthesize("Hi.")

    asyncio.run(run())
    assert stream.closed


# Giới hạn dữ liệu thực nhận khi dịch vụ không khai báo dung lượng.
def test_actual_stream_size_is_bounded_even_without_content_length():
    class OversizeStream(httpx.AsyncByteStream):
        # Phát dữ liệu vượt mức cho phép để kiểm tra dừng đọc sớm.
        async def __aiter__(self):
            for _ in range(6):
                yield b"x" * (1024 * 1024)
            pytest.fail("Read beyond bounded response")

    # Xác nhận bộ chuyển đổi từ chối luồng quá lớn.
    async def run():
        async with httpx.AsyncClient(
            transport=httpx.MockTransport(lambda request: httpx.Response(200, stream=OversizeStream()))
        ) as http:
            with pytest.raises(TtsError):
                await TtsApi(http, "https://example.com", "key", "model", "voice").synthesize("Hi.")

    asyncio.run(run())


@pytest.mark.parametrize(
    "audio",
    [
        b"",
        b"RIFF" + b"\x00" * 100,
        wav_audio()[:-2],
        wav_audio() + b"extra",
        wav_audio(width=1),
        wav_audio(channels=3),
        wav_audio(frames=0),
        wav_audio(rate=1),
        wav_audio()[:40] + struct.pack("<I", 1000000) + wav_audio()[44:],
        b"x" * (5 * 1024 * 1024 + 1),
    ],
)
# Từ chối tệp hỏng, sai định dạng hoặc không đầy đủ.
def test_audio_validator_rejects_invalid_or_incomplete_pcm(audio):
    with pytest.raises(TtsError):
        validate_tts_audio(audio)


@pytest.mark.parametrize("channels", [1, 2])
# Chấp nhận PCM16 một hoặc hai kênh với toàn bộ khung hợp lệ.
def test_audio_validator_decodes_all_pcm_frames(channels):
    validate_tts_audio(wav_audio(channels=channels))


@pytest.mark.parametrize(
    "audio",
    [
        # Khung mono PCM16 có số byte lẻ không phải một khung hoàn chỉnh.
        wav_audio()[:4]
        + struct.pack("<I", len(wav_audio()) - 6)
        + wav_audio()[8:40]
        + struct.pack("<I", 201)
        + wav_audio()[44:]
        + b"\x00\x00",
        # Khai báo block alignment không khớp mono PCM16.
        wav_audio()[:32] + struct.pack("<H", 4) + wav_audio()[34:],
    ],
)
# Từ chối thông số PCM mâu thuẫn hoặc khung âm thanh bị cắt.
def test_audio_validator_rejects_inconsistent_pcm_metadata(audio):
    with pytest.raises(TtsError):
        validate_tts_audio(audio)
