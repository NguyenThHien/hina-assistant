# Mô tả khung cảnh và trả lời câu hỏi về ảnh.
import re
from functools import partial

from hina.core.limits import ProcessingLimits
from hina.modules.intent.model import Intent, NluIntent
from hina.modules.scene.api import VisualResult
from hina.shared.http import ApiInvalidResult
from hina.shared.steps import Note, StepRunner
from hina.shared.text import normalize_words


class TargetClarification(Exception):
    pass


# Chuẩn hóa nội dung mà không thêm thông tin thị giác chưa được xác minh.
def unique_sentences(text: str) -> str:
    lines = []
    seen = set()
    for line in re.split(r"(?<=[.!?])\s+|\n+", text):
        line = line.strip()
        key = " ".join(line.casefold().split())
        if key and key not in seen:
            lines.append(line)
            seen.add(key)
    return "\n".join(lines)


# Chuyển trạng thái VLM sang phản hồi đúng phạm vi, không đọc đối tượng khác thay thế.
def visual_response(result: VisualResult, target: str | None, *, caption: bool, query: str = "") -> str:
    if not isinstance(result, VisualResult):
        raise ApiInvalidResult("Kết quả phân tích hình ảnh không đúng cấu trúc.")
    if result.target_status == "NOT_FOUND":
        return (
            f"Hina chưa xác định được {target} trong khung hình. "
            "Bạn vui lòng hướng camera về phía đồ vật và thử lại."
        )
    if result.target_status == "AMBIGUOUS":
        raise TargetClarification(
            f"Hina nhận thấy có nhiều {target} trong khung hình. "
            "Bạn vui lòng nói rõ vị trí hoặc đặc điểm của đồ vật bạn muốn hỏi."
        )
    normalized = f" {normalize_words(query)} "
    safety_questions = {
        "sang duong",
        "qua duong",
        "di tiep duoc",
        "co an toan",
        "di qua duoc",
        "uong duoc khong",
        "uong thuoc",
        "lieu luong",
        "chan doan",
        "co doc khong",
    }
    if not caption and any(f" {phrase} " in normalized for phrase in safety_questions):
        return (
            "Hina chưa đủ dữ liệu đáng tin cậy để xác minh thông tin an toàn bạn đang hỏi. "
            "Bạn không nên chỉ dựa vào thông tin từ Hina để quyết định di chuyển hoặc xử lý sức khỏe."
        )
    if not result.text.strip():
        raise ApiInvalidResult("Nội dung phân tích hình ảnh bị rỗng.")
    return unique_sentences(result.text)


class DescribeScene:
    def __init__(self, ai, steps: StepRunner, limits: ProcessingLimits) -> None:
        self._ai, self._steps, self._limits = ai, steps, limits

    async def run(self, item: NluIntent, image: bytes, note: Note) -> str:
        caption = item.intent == Intent.DESCRIBE_SCENE
        result = await self._steps.run(
            partial(
                self._ai.vlm.analyze,
                image,
                item.query,
                item.target_obj,
                mode="caption" if caption else "qa",
            ),
            note=note,
            stage="vision",
            input={
                "query": item.query,
                "target": item.target_obj,
                "mode": "caption" if caption else "qa",
                "image": {"bytes": len(image)},
            },
            timeout_s=self._limits.vlm_timeout_s,
        )
        return visual_response(result, item.target_obj, caption=caption, query=item.query)
