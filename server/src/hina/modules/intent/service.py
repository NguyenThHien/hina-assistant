# Bước 2: văn bản thành danh sách ý định.
from functools import partial

from hina.core.limits import ProcessingLimits
from hina.modules.intent.model import NluError, NluResult
from hina.shared.pool import QueueBusy
from hina.shared.steps import Note, StepRunner


class IntentStep:
    def __init__(self, ai, steps: StepRunner, limits: ProcessingLimits) -> None:
        self._ai, self._steps, self._limits = ai, steps, limits

    # Lỗi nhà cung cấp không được biến thành UNKNOWN.
    async def parse(self, text: str, request_id: int, note: Note) -> NluResult:
        try:
            result = await self._steps.run(
                partial(self._ai.nlu.parse, text, request_id),
                note=note,
                stage="nlu",
                input={"text": text, "request_id": request_id},
                timeout_s=self._limits.nlu_timeout_s,
            )
        except TimeoutError:
            raise NluError("NLU_TIMEOUT") from None
        except (NluError, QueueBusy):
            raise
        except Exception:
            raise NluError("NLU_PROCESSING_ERROR") from None
        if not isinstance(result, NluResult) or result.request_id != request_id:
            raise NluError("NLU_INVALID_RESULT")
        return result
