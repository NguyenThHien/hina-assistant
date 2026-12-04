from hina.ai.base import Detection
from hina.geometry import area, direction

HAZARD_LABELS = frozenset(
    {
        "person",
        "motorcycle",
        "car",
        "bicycle",
        "bus",
        "truck",
        "train",
        "chair",
        "bench",
        "couch",
        "dining table",
        "potted plant",
        "suitcase",
        "fire hydrant",
    }
)
# Diện tích tối thiểu của vùng vật cản so với toàn khung hình.
MIN_OBSTACLE_AREA_RATIO = 0.3


# Cảnh báo vật cản chiếm nhiều khung hình; YOLO không cung cấp khoảng cách mét.
def assess(items: list[Detection]) -> dict | None:
    for item in items:
        if item.label in HAZARD_LABELS and area(item.box) >= MIN_OBSTACLE_AREA_RATIO:
            return {
                "type": "alert",
                "level": "warning",
                "label": item.label,
                "direction": direction(item.box),
            }
    return None
