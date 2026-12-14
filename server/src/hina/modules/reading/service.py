import asyncio
import logging
from contextlib import nullcontext

from pydantic import ValidationError

from hina.core.limits import ProcessingLimits
from hina.modules.objects.api import DetectionBoxError
from hina.modules.reading.api import OcrError, OcrResult
from hina.shared.image import CropError, crop, prepare_image
from hina.shared.pool import QueueBusy
from hina.shared.steps import Note, noop
from hina.shared.validation import intersection_over_union, valid_box, valid_confidence

log = logging.getLogger(__name__)

CAMERA_UNAVAILABLE = "Hina chưa nhận được hình ảnh từ camera. Bạn vui lòng kiểm tra camera và thử lại."
DETECTION_UNAVAILABLE = "Hina tạm thời không thể xác định đồ vật cần đọc chữ. Bạn vui lòng thử lại sau."
CROP_UNAVAILABLE = (
    "Hina chưa thu nhận được hình ảnh rõ ràng của đồ vật cần đọc chữ. "
    "Bạn vui lòng điều chỉnh camera và thử lại."
)
OCR_UNAVAILABLE = "Hina tạm thời không thể đọc chữ. Bạn vui lòng thử lại sau."
OCR_INVALID = "Hina không thể xử lý nội dung văn bản vừa nhận diện. Bạn vui lòng thử lại."
OCR_UNREADABLE = (
    "Hina phát hiện có chữ nhưng chưa đọc rõ nội dung. Bạn vui lòng đưa camera lại gần, "
    "giữ camera ổn định hoặc điều chỉnh ánh sáng và thử lại."
)


class ReadText:
    # Tách việc đọc chữ khỏi điều phối ASR, NLU và phát phản hồi.
    def __init__(self, ocr, detector, limits: ProcessingLimits, *, pool=None) -> None:
        self._ocr, self._detector, self._limits = ocr, detector, limits
        self._pool = pool

    # Chọn đúng phạm vi rồi đọc một lần; không dùng toàn ảnh khi mục tiêu có lỗi.
    async def read(self, image: bytes | None, target: str | None, query: str, note: Note = noop) -> str:
        if image is None:
            return CAMERA_UNAVAILABLE
        if target is not None:
            note("objects:start", input={"target": target, "image": {"bytes": len(image)}}, status="running")
            image, message = await self._target(image, target, query)
            note(
                "objects",
                output=message or {"cropped": {"bytes": len(image)}},
                status="failed" if message else "completed",
            )
            if message:
                return message
        note("ocr:start", input={"image": {"bytes": len(image)}}, status="running")
        try:
            async with self._pool.slot("ocr") if self._pool else nullcontext():
                async with asyncio.timeout(self._limits.ocr_timeout_s):
                    image = await asyncio.to_thread(
                        prepare_image, image, self._limits.image_max_side, self._limits.image_max_pixels
                    )
                    result = await self._ocr.read(image)
                    note("ocr", output=result, status="completed")
                    if not isinstance(result, OcrResult):
                        raise OcrError("OCR_INVALID_RESULT")
                    if len(result.regions) > self._limits.max_ocr_regions:
                        raise OcrError("OCR_INVALID_RESULT")
                    return self._compose(result, target is not None)
        except OcrError as error:
            note("ocr", status="failed", error=error.code, message=str(error))
            log.warning("Đọc chữ lỗi %s (ảnh %d byte).", error.code, len(image))
            return OCR_INVALID if error.code == "OCR_INVALID_RESULT" else OCR_UNAVAILABLE
        except ValidationError as error:
            note("ocr", status="failed", error="ValidationError", message=str(error))
            return OCR_INVALID
        except QueueBusy:
            raise
        except Exception as error:
            # TimeoutError ở đây là quá ocr_timeout_s cho cả bước đọc.
            note("ocr", status="failed", error=type(error).__name__, message=str(error))
            log.warning("Đọc chữ lỗi %s (ảnh %d byte).", type(error).__name__, len(image))
            return OCR_UNAVAILABLE

    # Không tự chọn giữa nhiều đồ vật; chỉ cắt vùng hợp lệ có đủ độ tin cậy.
    async def _target(self, image: bytes, target: str, query: str) -> tuple[bytes | None, str | None]:
        try:
            async with self._pool.slot("objects") if self._pool else nullcontext():
                async with asyncio.timeout(self._limits.detector_timeout_s):
                    detections = await self._detector.detect(image, target, query)
                    candidates = []
                    for detection in detections:
                        if not valid_confidence(detection.confidence):
                            return None, DETECTION_UNAVAILABLE
                        if detection.confidence < self._limits.detection_min_confidence:
                            continue
                        if not valid_box(detection.box):
                            return None, CROP_UNAVAILABLE
                        if not any(
                            intersection_over_union(detection.box, prior.box)
                            >= self._limits.duplicate_iou_threshold
                            for prior in candidates
                        ):
                            candidates.append(detection)
                    if not candidates:
                        return None, (
                            f"Hina chưa xác định được {target} trong khung hình. "
                            f"Bạn vui lòng hướng camera về phía {target} và thử lại."
                        )
                    if len(candidates) > 1:
                        return None, (
                            f"Hina phát hiện nhiều {target} trong khung hình. Bạn vui lòng hướng camera "
                            f"gần hơn về phía {target} cần đọc chữ hoặc mô tả rõ hơn đối tượng."
                        )
                    return await asyncio.to_thread(
                        crop, image, candidates[0].box, min_side_px=self._limits.crop_min_side_px
                    ), None
        except (CropError, DetectionBoxError):
            return None, CROP_UNAVAILABLE
        except QueueBusy:
            raise
        except Exception:
            return None, DETECTION_UNAVAILABLE

    # Giữ thứ tự bố cục của API, lọc trùng theo vị trí và đánh dấu phần chưa đọc rõ.
    def _compose(self, result: OcrResult, targeted: bool) -> str:
        if not result.regions:
            return (
                "Hina chưa phát hiện được chữ trên đồ vật bạn yêu cầu. Bạn vui lòng hướng camera "
                "về phía có chữ của đồ vật và thử lại."
                if targeted
                else (
                    "Hina chưa phát hiện được chữ trong khung hình. Bạn vui lòng điều "
                    "chỉnh camera và thử lại."
                )
            )
        selected = []
        groups = {}
        for region in sorted(result.regions, key=lambda item: item.order):
            text = " ".join(region.text.split())
            duplicate = next(
                (
                    index
                    for index in groups.get(text, [])
                    if intersection_over_union(region.box, selected[index].box)
                    >= self._limits.duplicate_iou_threshold
                ),
                None,
            )
            if duplicate is None:
                groups.setdefault(text, []).append(len(selected))
                selected.append(region)
            elif region.confidence > selected[duplicate].confidence:
                selected[duplicate] = region.model_copy(update={"order": selected[duplicate].order})
        readable = [
            bool(region.text.strip()) and region.confidence >= self._limits.ocr_min_confidence
            for region in selected
        ]
        if not any(readable):
            return OCR_UNREADABLE
        parts, unclear = [], False
        for region, valid in zip(selected, readable, strict=True):
            if not valid and unclear:
                continue  # các đoạn mờ liền nhau chỉ báo một lần
            unclear = not valid
            text = region.text if valid else "Đoạn chữ không đọc rõ"
            suffix = (
                "\n" if region.break_after == "LINE_BREAK" else " " if region.break_after == "SPACE" else ""
            )
            parts.append(text + suffix)
        content = "".join(parts).strip()
        return content if all(readable) else "Hina chỉ đọc được một phần nội dung văn bản.\n" + content
