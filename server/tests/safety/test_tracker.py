import pytest

from hina.core.limits import ProcessingLimits
from hina.modules.objects.api import Detection
from hina.modules.safety.model import HazardTracker


# MEDIUM cần hai khung; HIGH có căn cứ hình ảnh được phát ngay, không bịa mét.
def test_medium_stability_high_priority_and_no_distance_claim():
    tracker = HazardTracker(ProcessingLimits(_env_file=None))
    medium = Detection("chair", (0.2, 0.1, 0.7, 0.7), 0.9)
    assert tracker.update([medium], 1, 100) == []
    alerts = tracker.update([medium], 1.1, 100.1)
    assert alerts[0]["risk_level"] == "MEDIUM"
    track_id = alerts[0]["track_id"]
    high = Detection("chair", (0.1, 0.05, 0.9, 0.95), 0.9)
    urgent = tracker.update([high], 1.2, 100.2)
    assert urgent[0] == {"type": "alert_clear", "track_id": track_id}
    assert urgent[1]["risk_level"] == "HIGH"
    assert urgent[1]["track_id"] == track_id
    assert "distance_m" not in urgent[1]
    assert tracker.update([high], 1.3, 100.3) == []
    assert tracker.update([high], 3.3, 102.3)[0]["risk_level"] == "HIGH"


# Một khung mất dấu không xóa cảnh báo và không khẳng định môi trường an toàn.
def test_lost_track_requires_continuous_valid_frames():
    tracker = HazardTracker(ProcessingLimits(_env_file=None))
    high = Detection("car", (0.1, 0.05, 0.9, 0.95), 0.9)
    tracker.update([high], 1, 100)
    assert tracker.update([], 1.1, 100.1) == []
    for tick in (1.3, 1.5, 1.7, 1.9):
        assert tracker.update([], tick, 99 + tick) == []
    clears = tracker.update([], 2.11, 101.11)
    assert clears[0]["type"] == "alert_clear"
    assert "safe" not in str(clears).lower()


# Model cảnh báo trả nhãn viết hoa và dùng tên lớp riêng của nó.
@pytest.mark.parametrize("label", ["Person", "Vehicle", "Bike", "Auto", "Table", "Tree", "Box"])
def test_obstacle_model_labels_raise_an_alert(label):
    tracker = HazardTracker(ProcessingLimits(_env_file=None))
    events = tracker.update([Detection(label, (0.1, 0.05, 0.9, 0.95), 0.9)], 1, 100)
    assert [event["type"] for event in events] == ["alert"]


def alerts(events):
    return [event for event in events if event["type"] == "alert"]


# Camera rung làm mất dấu rồi bắt lại cùng một vật thì không đọc lại ngay.
def test_same_object_on_a_new_track_is_not_announced_again_within_the_repeat_window():
    tracker = HazardTracker(ProcessingLimits(_env_file=None, safety_high_repeat_s=10))
    near = Detection("person", (0.1, 0.05, 0.9, 0.95), 0.9)
    assert alerts(tracker.update([near], 1, 100))
    tracker.update([], 2, 101)
    tracker.update([], 3.5, 102.5)
    assert tracker.tracks == {}
    assert alerts(tracker.update([near], 4, 103)) == []
    assert alerts(tracker.update([near], 11.5, 110.5))


# Vật đổi sang vị trí khác vẫn được báo; quay lại vị trí cũ ngay thì không đọc lại.
def test_position_flapping_is_announced_once_per_position():
    tracker = HazardTracker(ProcessingLimits(_env_file=None, safety_high_repeat_s=10))
    ahead = Detection("person", (0.2, 0.05, 0.85, 0.95), 0.9)
    left = Detection("person", (0.0, 0.05, 0.6, 0.95), 0.9)
    frames = [ahead, left, ahead, left]
    spoken = [alerts(tracker.update([seen], 1 + i * 0.5, 100 + i * 0.5)) for i, seen in enumerate(frames)]
    assert [bool(item) for item in spoken] == [True, True, False, False]
