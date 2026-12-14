# Bước 1: âm thanh của người dùng thành văn bản.
import asyncio
from functools import partial

from hina.core.limits import ProcessingLimits
from hina.modules.request.model import RequestError
from hina.modules.speech.asr_api import AsrError, AsrResult
from hina.shared.audio import prepare_request_audio
from hina.shared.pool import QueueBusy
from hina.shared.steps import Note, StepRunner, noop
from hina.shared.validation import valid_confidence


class SpeechInput:
    def __init__(self, ai, steps: StepRunner, limits: ProcessingLimits) -> None:
        self._ai, self._steps, self._limits = ai, steps, limits

    # Giới hạn cả tiền xử lý; lỗi audio không được dùng làm quyết định xác nhận.
    async def prepare(self, audio: bytes, note: Note = noop) -> bytes:
        try:
            async with asyncio.timeout(self._limits.audio_preprocess_timeout_s):
                prepared = await asyncio.to_thread(
                    prepare_request_audio, audio, self._limits.max_audio_seconds
                )
            note("audio", input={"bytes": len(audio)}, output={"bytes": len(prepared)}, status="completed")
            return prepared
        except (ValueError, TimeoutError) as error:
            note("audio", status="failed", input={"bytes": len(audio)}, message=str(error))
            raise RequestError("INVALID_AUDIO", "Không thể xử lý âm thanh. Bạn vui lòng nói lại.") from None

    # Chỉ nhận văn bản có confidence trực tiếp từ API đủ cao.
    async def transcribe(self, audio: bytes, note: Note = noop, *, stage: str = "asr") -> str:
        try:
            result = await self._steps.run(
                partial(self._ai.asr.transcribe, audio),
                note=note,
                stage=stage,
                input={"bytes": len(audio)},
                timeout_s=self._limits.asr_timeout_s,
            )
        except TimeoutError:
            raise AsrError("ASR_TIMEOUT") from None
        except AsrError:
            raise
        except QueueBusy:
            raise
        except Exception:
            raise AsrError("ASR_PROCESSING_ERROR") from None
        if not isinstance(result, AsrResult) or not isinstance(result.text, str):
            raise AsrError("ASR_PROCESSING_ERROR")
        text = result.text.strip()
        if not text:
            raise AsrError("ASR_EMPTY_RESULT")
        if not valid_confidence(result.confidence):
            raise AsrError("ASR_INVALID_CONFIDENCE")
        if result.confidence <= self._limits.asr_min_confidence:
            raise AsrError("ASR_LOW_CONFIDENCE")
        return text
