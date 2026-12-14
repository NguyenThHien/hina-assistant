# Chọn chức năng theo ý định và đổi lỗi dịch vụ thành câu trả lời cho người dùng.
import time

from hina.core.limits import ProcessingLimits
from hina.modules.chat.service import GeneralChat
from hina.modules.intent.model import Intent, NluIntent, Scope
from hina.modules.objects.service import FindObject
from hina.modules.reading.service import CAMERA_UNAVAILABLE, ReadText
from hina.modules.scene.service import DescribeScene, TargetClarification
from hina.shared.deepinfra import ContentBlocked
from hina.shared.http import ApiInvalidResult
from hina.shared.pool import ModulePool, QueueBusy
from hina.shared.steps import Note, StepRunner, elapsed_ms

UNKNOWN_PROMPT = "Mình chưa hiểu yêu cầu, bạn nói lại giúp mình."
_SCENE_INTENTS = {Intent.DESCRIBE_SCENE, Intent.SCENE_QA, Intent.DETAIL_QA}
_QA_UNAVAILABLE = "Hina tạm thời không thể phân tích hình ảnh để trả lời câu hỏi. Bạn vui lòng thử lại sau."
_UNAVAILABLE = {
    Intent.GENERAL_QA: "Hina tạm thời không thể trả lời câu hỏi của bạn. Bạn vui lòng thử lại sau.",
    Intent.DESCRIBE_SCENE: "Hina tạm thời không thể mô tả hình ảnh. Bạn vui lòng thử lại sau.",
    Intent.SCENE_QA: _QA_UNAVAILABLE,
    Intent.DETAIL_QA: _QA_UNAVAILABLE,
}


class FeatureRouter:
    def __init__(self, ai, steps: StepRunner, pool: ModulePool, limits: ProcessingLimits) -> None:
        self._ai, self._pool, self._limits = ai, pool, limits
        self._find_object = FindObject(ai, steps, limits)
        self._scene = DescribeScene(ai, steps, limits)
        self._chat = GeneralChat(ai, steps, limits)

    async def execute(self, item: NluIntent, image: bytes | None, note: Note) -> str:
        started = time.perf_counter()
        request = {"intent": item.intent.value, "target": item.target_obj, "query": item.query}
        note("route:start", input=request, image=image if item.scope != Scope.NONE else None)

        def done(content: str, **failure) -> str:
            note(
                "route",
                intent=item.intent.value,
                output=content,
                status="failed" if failure else "completed",
                ms=elapsed_ms(started),
                **failure,
            )
            return content.strip()

        def failed(content: str, error: Exception) -> str:
            return done(content, error=type(error).__name__, message=str(error))

        if item.scope != Scope.NONE and image is None:
            return done(CAMERA_UNAVAILABLE, message="Không có ảnh từ App")
        try:
            return done(await self._dispatch(item, image, note))
        except (TargetClarification, QueueBusy):
            raise
        except ContentBlocked as error:
            return failed(
                "Hina không thể hỗ trợ nội dung câu hỏi này. Bạn vui lòng đưa ra câu hỏi khác.", error
            )
        except ApiInvalidResult as error:
            what = "nội dung mô tả" if item.intent == Intent.DESCRIBE_SCENE else "câu trả lời"
            return failed(f"Hina chưa thể tạo {what} phù hợp. Bạn vui lòng thử lại.", error)
        except Exception as error:
            fallback = "Hina tạm thời không thể nhận diện đồ vật. Bạn vui lòng thử lại sau."
            return failed(_UNAVAILABLE.get(item.intent, fallback), error)

    async def _dispatch(self, item: NluIntent, image: bytes | None, note: Note) -> str:
        if item.intent == Intent.READ_TEXT:
            reader = ReadText(
                self._ai.ocr,
                self._ai.target_finder,
                self._limits,
                pool=self._pool,
            )
            return await reader.read(image, item.target_obj, item.query, note)
        if item.intent == Intent.OBJECT_QUERY:
            return await self._find_object.run(item, image, note)
        if item.intent == Intent.GENERAL_QA:
            return await self._chat.run(item, note)
        if item.intent in _SCENE_INTENTS:
            return await self._scene.run(item, image, note)
        return UNKNOWN_PROMPT
