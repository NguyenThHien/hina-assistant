import asyncio
from types import SimpleNamespace

from hina.core.limits import ProcessingLimits
from hina.modules.request.service import RequestPipeline
from hina.modules.speech.asr_api import AsrResult


# Chỉ giả ASR và TTS; lệnh giọng nói không được chạm đến NLU.
def heard(text: str):
    async def transcribe(_audio):
        return AsrResult(text, 0.99)

    async def synthesize(_text):
        return b""

    asr, tts = SimpleNamespace(transcribe=transcribe), SimpleNamespace(synthesize=synthesize)
    ai = SimpleNamespace(asr=asr, tts=tts)
    pipeline = RequestPipeline(ai, limits=ProcessingLimits(_env_file=None))
    return asyncio.run(pipeline.handle(b"pcm", None))


def test_hina_ket_thuc_ends_at_once():
    reply = heard("Hina, kết thúc!")
    assert reply.intent == "END_SESSION"
    assert reply.end_session
    assert not reply.confirmation_required


def test_bare_ket_thuc_still_asks_first():
    reply = heard("kết thúc")
    assert reply.confirmation_required
    assert not reply.end_session


# Giọng Server quá chậm thì tắt đi: điện thoại đọc ngay, không ai phải chờ.
def test_disabled_server_voice_lets_the_phone_speak():
    async def transcribe(_audio):
        return AsrResult("Hina kết thúc", 0.99)

    spoken = []

    async def synthesize(text):
        spoken.append(text)
        return b""

    ai = SimpleNamespace(
        asr=SimpleNamespace(transcribe=transcribe), tts=SimpleNamespace(synthesize=synthesize)
    )
    limits = ProcessingLimits(_env_file=None, server_tts_enabled=False)
    reply = asyncio.run(RequestPipeline(ai, limits=limits).handle(b"pcm", None))
    assert reply.tts_fallback and not spoken
