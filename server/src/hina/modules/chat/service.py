# Trả lời câu hỏi không liên quan đến hình ảnh.
from functools import partial

from hina.core.limits import ProcessingLimits
from hina.modules.chat.api import GeneralResult
from hina.modules.intent.model import NluIntent
from hina.shared.http import ApiInvalidResult
from hina.shared.steps import Note, StepRunner


class GeneralChat:
    def __init__(self, ai, steps: StepRunner, limits: ProcessingLimits) -> None:
        self._ai, self._steps, self._limits = ai, steps, limits

    async def run(self, item: NluIntent, note: Note) -> str:
        answer = await self._steps.run(
            partial(self._ai.general_qa.answer, item.query),
            note=note,
            stage="general_qa",
            input={"query": item.query},
            timeout_s=self._limits.general_qa_timeout_s,
        )
        if not isinstance(answer, GeneralResult):
            raise ApiInvalidResult("Nội dung trả lời không hợp lệ.")
        return answer.response_text
