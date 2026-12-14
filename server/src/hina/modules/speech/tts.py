# Bước cuối: văn bản trả lời thành giọng đọc.
import asyncio
import logging
from functools import partial

from hina.core.limits import ProcessingLimits
from hina.modules.intent.model import Intent
from hina.modules.request.model import Reply
from hina.modules.speech.tts_api import validate_tts_audio
from hina.shared.steps import Note, StepRunner, noop

log = logging.getLogger(__name__)


class SpeechOutput:
    def __init__(self, ai, steps: StepRunner, limits: ProcessingLimits) -> None:
        self._ai, self._steps, self._limits = ai, steps, limits

    async def reply(
        self, intent: Intent | str, text: str, *, note: Note = noop, phone_voice: bool = False, **flags
    ) -> Reply:
        audio = b"" if phone_voice else await self.speak(text, note)
        return Reply(intent, text, audio, tts_fallback=not audio, **flags)

    # Trả rỗng để điện thoại tự đọc nếu giọng máy chủ tắt, quá dài hoặc lỗi.
    async def speak(self, text: str, note: Note = noop) -> bytes:
        if not self._limits.server_tts_enabled:
            return b""
        if len(text) > self._limits.tts_max_chars:
            note("tts", status="skipped", reason="text_exceeds_limit", chars=len(text))
            return b""
        try:
            async with asyncio.timeout(self._limits.tts_timeout_s):
                audio = await self._steps.run(
                    partial(self._ai.tts.synthesize, text),
                    note=note,
                    stage="tts",
                    input={"text": text},
                    timeout_s=self._limits.tts_timeout_s,
                )
                validate_tts_audio(audio)
                return audio
        except Exception:
            log.warning("Tổng hợp giọng nói gián đoạn; chỉ gửi văn bản.")
            return b""
