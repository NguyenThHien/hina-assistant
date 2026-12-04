# Xử lý lượt hỏi đáp có thể hủy, độc lập với giám sát an toàn.

import asyncio
import logging
import time
from collections.abc import Callable
from dataclasses import dataclass
from functools import partial

from hina.ai.base import AiServices, Intent
from hina.ai.objects import normalize_words, target_labels
from hina.preprocess.audio import audio_metrics
from hina.preprocess.image import CropError, crop

log = logging.getLogger(__name__)
_NEEDS_IMAGE = frozenset({Intent.READ_TEXT, Intent.DESCRIBE_SCENE, Intent.ANSWER_VISUAL_QUESTION})
END_PROMPT = "Bạn muốn kết thúc phiên phải không? Nói đồng ý hoặc tiếp tục, hoặc dùng nút xác nhận."
GOODBYE = "Đã kết thúc phiên. Tạm biệt bạn."
UNKNOWN_PROMPT = "Mình chưa hiểu yêu cầu, bạn nói lại giúp mình."
_YES = frozenset({"dong y", "xac nhan", "co", "dung roi", "ket thuc", "dung phien"})
_NO = frozenset({"khong", "khong dong y", "tiep tuc", "huy", "khong ket thuc"})
Note = Callable[..., None]


# Bỏ qua sự kiện khi không ghi nhật ký gỡ lỗi.
def _noop(stage: str, **data: object) -> None:
    pass


# Kết quả trả cho người dùng; kết thúc phiên cần xác nhận riêng.
@dataclass(frozen=True)
class Reply:
    intent: Intent | str
    text: str
    audio: bytes
    end_session: bool = False
    confirmation_required: bool = False
    warning: str | None = None


# Điều phối nhận dạng giọng nói, hiểu yêu cầu, phân tích ảnh và tổng hợp âm thanh.
class Orchestrator:
    # Lưu dịch vụ và giới hạn xử lý của phiên.
    def __init__(
        self,
        ai: AiServices,
        *,
        tts_timeout_s: float = 20,
        vlm_timeout_s: float = 90,
        stage_timeout_s: float = 40,
        max_read_boxes: int = 64,
        min_box_confidence: float = 0.5,
        object_aliases: dict[str, str] | None = None,
        tts_max_chars: int = 1000,
        min_audio_db: float = -55,
    ) -> None:
        self._ai = ai
        self._tts_timeout_s = tts_timeout_s
        self._vlm_timeout_s = vlm_timeout_s
        self._stage_timeout_s = stage_timeout_s
        self._max_read_boxes = max_read_boxes
        self._min_confidence = min_box_confidence
        self._object_aliases = object_aliases
        self._tts_max_chars = tts_max_chars
        self._min_audio_db = min_audio_db

    # Xử lý một lượt hỏi đáp và truyền yêu cầu hủy đến các dịch vụ.
    async def handle(
        self,
        audio: bytes,
        image: bytes | None,
        note: Note = _noop,
        *,
        awaiting_confirmation: bool = False,
    ) -> Reply:
        metrics = audio_metrics(audio)
        if metrics["rms_db"] < self._min_audio_db or metrics["duration_s"] < 0.2:
            note("asr", status="skipped", input=metrics, reason="audio_too_quiet_or_short")
            return await self._reply(
                "ASR_EMPTY", "Mình chưa nghe rõ. Bạn đưa micro gần hơn và nói lại nhé.", note=note
            )
        try:
            text = await self._run(
                partial(self._ai.asr.transcribe, audio),
                note=note,
                stage="asr",
                input={"bytes": len(audio), **metrics},
            )
        except Exception:
            return await self._reply(
                "ASR_ERROR", "Không nhận dạng được âm thanh. Bạn nói lại giúp mình.", note=note
            )
        if not isinstance(text, str) or not text.strip() or not any(c.isalpha() for c in text):
            return await self._reply(
                "ASR_EMPTY", "Mình chưa nghe rõ. Bạn đưa micro gần hơn và nói lại nhé.", note=note
            )
        text = text.strip()
        if awaiting_confirmation:
            return await self._confirm_voice(text, note)
        try:
            nlu = await self._run(
                partial(self._ai.nlu.parse, text), note=note, stage="nlu", input={"text": text}
            )
        except Exception:
            return await self._reply(
                "NLU_ERROR", "Chưa xử lý được yêu cầu. Bạn thử nói lại sau nhé.", note=note
            )
        if nlu.error:
            message = (
                "Câu nói quá dài, bạn nói ngắn hơn nhé."
                if nlu.error == "nlu_truncated"
                else "Bộ hiểu yêu cầu đang gián đoạn. Bạn thử lại sau nhé."
            )
            return await self._reply("NLU_ERROR", message, note=note)
        if nlu.intent is Intent.END_SESSION:
            return await self._reply(Intent.END_SESSION, END_PROMPT, note=note, confirmation_required=True)
        if nlu.intent in _NEEDS_IMAGE and image is None:
            return await self._reply(
                "NO_IMAGE", "Chưa nhận được hình ảnh. Bạn hướng lại camera và thử lại nhé.", note=note
            )
        started = time.perf_counter()
        warning = None
        try:
            if nlu.intent is Intent.READ_TEXT:
                content, warning = await self._read_text(image, nlu.target_obj, note)
                if not content.strip():
                    content = (
                        "Không đọc được chữ. Bạn giữ máy ổn định, đưa camera gần chữ hơn và thử lại nhé."
                    )
            elif nlu.intent in {Intent.DESCRIBE_SCENE, Intent.ANSWER_VISUAL_QUESTION}:
                question = text if nlu.intent is Intent.ANSWER_VISUAL_QUESTION else None
                if nlu.intent is Intent.DESCRIBE_SCENE and nlu.target_obj:
                    question = f"Describe the {nlu.target_obj} in this image."
                content = await self._vlm(image, question, note)
                if not isinstance(content, str) or not content.strip():
                    return await self._reply(
                        "VISUAL_EMPTY", "Chưa phân tích được ảnh. Bạn hướng lại camera và thử lại.", note=note
                    )
            else:
                content = UNKNOWN_PROMPT
        except Exception:
            code = "OCR_ERROR" if nlu.intent is Intent.READ_TEXT else "VISUAL_ERROR"
            return await self._reply(
                code, "Không xử lý được hình ảnh. Bạn giữ máy ổn định và chụp lại nhé.", note=note
            )
        note("route", intent=nlu.intent.name, output=content, status="completed", ms=_ms(started))
        reply = await self._reply(nlu.intent, content.strip(), note=note, warning=warning)
        return reply

    # Chỉ chấp nhận câu đồng ý hoặc từ chối rõ ràng.
    async def _confirm_voice(self, text: str, note: Note = _noop) -> Reply:
        words = normalize_words(text)
        note("confirmation", input=text, output=words, status="completed")
        if words in _YES:
            return await self._reply(Intent.END_SESSION, GOODBYE, note=note, end_session=True)
        if words in _NO:
            return await self._reply("CONTINUE_SESSION", "Mình tiếp tục hỗ trợ bạn.", note=note)
        return await self._reply(Intent.END_SESSION, END_PROMPT, note=note, confirmation_required=True)

    # Cắt vật cần đọc hoặc giữ toàn ảnh khi chưa xác định được.
    async def _target_image(
        self, image: bytes, target: str | None, note: Note = _noop
    ) -> tuple[bytes, str | None]:
        if not target:
            return image, None
        labels = target_labels(target, self._object_aliases)
        try:
            detector = self._ai.target_detector
            detections = await self._run(
                partial(detector.detect, image),
                note=note,
                stage="objects",
                input={"target": target, "image_bytes": len(image)},
            )
            matches = [d for d in detections if d.label in labels and d.confidence >= self._min_confidence]
            if matches:
                chosen = max(matches, key=lambda d: d.confidence)
                return await asyncio.to_thread(crop, image, chosen.box), None
        except Exception:
            log.warning("Không xác định được vật cần đọc; chuyển sang đọc toàn ảnh.")
        return image, "Không xác định được vật cần đọc; mình sẽ thử đọc chữ trong toàn ảnh."

    # Đọc theo vị trí chữ và báo khi vượt giới hạn.
    async def _read_text(
        self, image: bytes, target: str | None = None, note: Note = _noop
    ) -> tuple[str, str | None]:
        image, warning = await self._target_image(image, target, note)
        ai = self._ai
        dets = await self._run(
            partial(ai.text_detector.detect, image),
            note=note,
            stage="text_detection",
            input={"image_bytes": len(image)},
        )
        boxes = [d.box for d in dets if d.confidence >= self._min_confidence]
        boxes.sort(key=lambda b: (round(b[1], 1), b[0]))
        if len(boxes) > self._max_read_boxes:
            warning = "Ảnh có nhiều chữ; mình đọc phần đầu. Bạn đưa camera gần phần tiếp theo để đọc tiếp."
            boxes = boxes[: self._max_read_boxes]
        crops = []
        for box in boxes:
            try:
                crops.append(await asyncio.to_thread(crop, image, box))
            except (CropError, OSError):
                log.warning("Bỏ qua vùng chữ không đọc được.")
        if not crops:
            return await self._run(
                partial(ai.ocr.read, image),
                note=note,
                stage="ocr",
                input={"image_bytes": len(image), "full_frame": True},
            ), warning
        # Đọc lần lượt để giới hạn tải và ngừng gửi dòng tiếp theo khi lượt bị hủy.
        parts = []
        for index, line in enumerate(crops, 1):
            text = await self._run(
                partial(ai.ocr.read, line),
                note=note,
                stage="ocr",
                input={"line": index, "total": len(crops), "image_bytes": len(line)},
            )
            if isinstance(text, str) and text.strip():
                parts.append(text.strip())
        result = parts[0] if len(parts) == 1 else "\n".join(f"{i}) {t}" for i, t in enumerate(parts, 1))
        return result, warning

    # Áp hạn chờ cho lời gọi API của từng bước xử lý.
    async def _run(
        self, fn, *, note: Note = _noop, stage: str, input: object = None, timeout_s: float | None = None
    ):
        started = time.perf_counter()
        note(f"{stage}:start", input=input, status="running")
        try:
            async with asyncio.timeout(timeout_s if timeout_s is not None else self._stage_timeout_s):
                result = await fn()
        except asyncio.CancelledError:
            note(stage, status="cancelled", ms=_ms(started))
            raise
        except Exception as error:
            note(stage, status="failed", error=type(error).__name__, message=str(error), ms=_ms(started))
            raise
        note(
            stage,
            status="failed" if getattr(result, "error", None) else "completed",
            output=result,
            ms=_ms(started),
        )
        return result

    # Giới hạn thời gian phân tích ảnh của mô hình.
    async def _vlm(self, image: bytes, question: str | None, note: Note = _noop) -> str:
        return await self._run(
            partial(self._ai.vlm.answer, image, question),
            note=note,
            stage="vision",
            input={"image_bytes": len(image), "question": question},
            timeout_s=self._vlm_timeout_s,
        )

    # Ghép văn bản và âm thanh thành kết quả trả lời.
    async def _reply(self, intent: Intent | str, text: str, *, note: Note = _noop, **flags) -> Reply:
        return Reply(intent, text, await self._speak(text, note), **flags)

    # Tổng hợp giọng nói, trả rỗng để điện thoại đọc nếu lỗi.
    async def _speak(self, text: str, note: Note = _noop) -> bytes:
        if len(text) > self._tts_max_chars:
            # Điện thoại đọc toàn bộ kết quả khi văn bản vượt giới hạn của mô hình.
            note("tts", status="skipped", reason="text_exceeds_limit", chars=len(text))
            return b""
        try:
            return await self._run(
                partial(self._ai.tts.synthesize, text),
                note=note,
                stage="tts",
                input={"text": text},
                timeout_s=self._tts_timeout_s,
            )
        except Exception:
            log.warning("Tổng hợp giọng nói gián đoạn; chỉ gửi văn bản.")
            return b""


# Tính thời gian đã trôi qua theo mili giây.
def _ms(start: float) -> int:
    return round((time.perf_counter() - start) * 1000)
