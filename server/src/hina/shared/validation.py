from typing import Annotated

from pydantic import Field

Confidence = Annotated[float, Field(strict=True, ge=0, le=1, allow_inf_nan=False)]


# Từ chối số giả, giá trị vô hạn và điểm nằm ngoài khoảng xác suất hợp lệ.
def valid_confidence(value: object) -> bool:
    return type(value) in (int, float) and 0 <= value <= 1


# Kiểm tra tọa độ chuẩn hóa trước khi cắt ảnh hoặc xác định vị trí.
def valid_box(box: object) -> bool:
    return (
        isinstance(box, (tuple, list))
        and len(box) == 4
        and all(valid_confidence(value) for value in box)
        and box[0] < box[2]
        and box[1] < box[3]
    )


# Đo mức chồng lặp để khử phát hiện trùng mà không xóa chữ lặp ở vị trí khác.
def intersection_over_union(left, right) -> float:
    width = max(0, min(left[2], right[2]) - max(left[0], right[0]))
    height = max(0, min(left[3], right[3]) - max(left[1], right[1]))
    intersection = width * height
    union = (
        (left[2] - left[0]) * (left[3] - left[1])
        + (right[2] - right[0]) * (right[3] - right[1])
        - intersection
    )
    return intersection / union if union > 0 else 0
