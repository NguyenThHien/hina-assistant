# Tìm một đồ vật theo tên, hoặc kể các đồ vật đang có trong khung hình.
from functools import partial

from hina.core.limits import ProcessingLimits
from hina.modules.intent.model import NluIntent
from hina.modules.objects.labels import vietnamese_name
from hina.shared.geometry import direction
from hina.shared.steps import Note, StepRunner
from hina.shared.text import normalize_words
from hina.shared.validation import intersection_over_union, valid_box, valid_confidence

_WHERE = {"left": "bên trái", "right": "bên phải", "ahead": "chính giữa"}
_DISTANCE_WORDS = ("khoang cach", "bao xa", "cach bao")


class FindObject:
    def __init__(self, ai, steps: StepRunner, limits: ProcessingLimits) -> None:
        self._ai, self._steps, self._limits = ai, steps, limits

    async def run(self, item: NluIntent, image: bytes, note: Note) -> str:
        detections = await self._steps.run(
            partial(self._ai.target_finder.detect, image, item.target_obj, item.query)
            if item.target_obj
            else partial(self._ai.object_detector.detect, image),
            note=note,
            stage="objects",
            input={"target": item.target_obj, "image": {"bytes": len(image)}},
            timeout_s=self._limits.detector_timeout_s,
        )
        grouped = self._group(self._reliable(detections, note), item.target_obj)
        if not grouped:
            return self._nothing_found(item.target_obj)
        content = (
            "Hina phát hiện "
            + "; ".join(f"{count} {name} ở {where}" for (name, where), count in grouped.items())
            + "."
        )
        if any(phrase in normalize_words(item.query) for phrase in _DISTANCE_WORDS):
            content += " Hina chưa có dữ liệu đo khoảng cách chính xác."
        return content

    # Bỏ vùng không hợp lệ, độ tin cậy thấp và vùng trùng nhau.
    def _reliable(self, detections, note: Note) -> list:
        selected, rows = [], []
        for detection in detections:
            decision = self._rejection(detection, selected)
            if decision is None:
                selected.append(detection)
            rows.append(
                {
                    "label": detection.label,
                    "confidence": detection.confidence,
                    "decision": decision or "Giữ lại",
                }
            )
        note("filter", output=rows, status="completed")
        return selected

    def _rejection(self, detection, selected) -> str | None:
        minimum = self._limits.detection_min_confidence
        if not valid_confidence(detection.confidence) or not valid_box(detection.box):
            return "Bỏ: dữ liệu không hợp lệ"
        if detection.confidence < minimum:
            return f"Bỏ: độ tin cậy {detection.confidence:.2f} thấp hơn {minimum:.2f}"
        if any(
            prior.label == detection.label
            and intersection_over_union(prior.box, detection.box) >= self._limits.duplicate_iou_threshold
            for prior in selected
        ):
            return "Bỏ: trùng với khung khác"
        return None

    # Đếm theo tên và hướng; không bịa khoảng cách khi chưa có phép đo.
    def _group(self, detections, target: str | None) -> dict:
        # Tên do người dùng đặt trong cấu hình được ưu tiên hơn bảng mặc định.
        names = {label: name for name, label in (self._limits.object_aliases or {}).items()}
        grouped = {}
        for detection in detections:
            position = direction(
                detection.box, self._limits.direction_left_boundary, self._limits.direction_right_boundary
            )
            name = target or names.get(detection.label) or vietnamese_name(detection.label)
            grouped[name, _WHERE[position]] = grouped.get((name, _WHERE[position]), 0) + 1
        return grouped

    @staticmethod
    def _nothing_found(target: str | None) -> str:
        if target:
            return (
                f"Hina chưa tìm thấy {target} trong khung hình hiện tại. "
                "Bạn vui lòng thay đổi hướng camera và thử lại."
            )
        return (
            "Hina chưa nhận diện rõ được đồ vật trong khung hình. Bạn vui lòng điều chỉnh "
            "hướng camera, giữ camera ổn định hoặc cải thiện ánh sáng và thử lại."
        )
