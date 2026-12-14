import io

import pytest
from PIL import Image

from hina.core.limits import ProcessingLimits
from hina.modules.intent.model import Intent
from hina.modules.objects.api import Detection
from hina.modules.safety.model import HazardTracker
from hina.modules.session.auth import AuthError, issue, verify
from hina.modules.session.protocol import Kind, ProtocolError, decode_frame, encode_frame
from hina.shared.image import CropError, crop

SECRET = "x" * 32


def png(w=100, h=200):
    buf = io.BytesIO()
    Image.new("RGB", (w, h), (10, 20, 30)).save(buf, format="PNG")
    return buf.getvalue()


def det(label="person", box=(0.4, 0.2, 0.6, 0.8)):
    return Detection(label, box, 0.9)


def test_frame_roundtrip_and_errors():
    assert decode_frame(encode_frame(Kind.AUDIO, 5, b"ab")) == (Kind.AUDIO, 5, b"ab")
    for bad in (b"", b"\x01\x00", b"\x63\x00\x00\x00\x01"):
        with pytest.raises(ProtocolError):
            decode_frame(bad)


def test_jwt_roundtrip_expiry_and_wrong_secret():
    assert verify(issue("s1", SECRET, 60), SECRET) == "s1"
    with pytest.raises(AuthError):
        verify(issue("s1", SECRET, -1), SECRET)
    with pytest.raises(AuthError):
        verify(issue("s1", SECRET, 60), "y" * 32)


def test_risk_unknown_distance_needs_large_box():
    tracker = HazardTracker(ProcessingLimits(_env_file=None))
    assert tracker.update([det(box=(0.4, 0.4, 0.5, 0.5))], 0, 0) == []
    alert = tracker.update([det(box=(0.2, 0.0, 0.8, 1.0))], 0.2, 1)[0]
    assert alert["risk_level"] == "HIGH" and "distance_m" not in alert


def test_large_common_coco_obstacle_is_warned_without_claiming_distance():
    tracker = HazardTracker(ProcessingLimits(_env_file=None))
    alert = tracker.update([det("chair", box=(0.1, 0.1, 0.9, 0.9))], 0, 0)[0]
    assert alert["hazard_type"] == "chair" and "distance_m" not in alert


def test_nlu_uses_seven_named_intents_and_session_controls_are_separate():
    assert {i.value for i in Intent} == {
        "READ_TEXT",
        "OBJECT_QUERY",
        "DESCRIBE_SCENE",
        "SCENE_QA",
        "DETAIL_QA",
        "GENERAL_QA",
        "UNKNOWN",
    }
    assert not hasattr(Intent, "END_SESSION")


def test_crop_returns_jpeg_with_box_pixels():
    out = crop(png(100, 200), (0.1, 0.2, 0.5, 0.6))
    assert out[:2] == b"\xff\xd8"
    assert Image.open(io.BytesIO(out)).size == (40, 80)


def test_crop_clamps_box_to_image_bounds():
    out = crop(png(100, 100), (-0.1, -0.1, 1.2, 1.2))
    assert Image.open(io.BytesIO(out)).size == (100, 100)


def test_crop_rejects_degenerate_box_and_bad_image():
    with pytest.raises(CropError):
        crop(png(100, 100), (0.5, 0.5, 0.5, 0.5))
    with pytest.raises(CropError):
        crop(b"not-an-image", (0.0, 0.0, 1.0, 1.0))


# Câu trả lời về ảnh phải còn hiệu lực sau khi phân tích ảnh và đọc giọng xong.
def test_visual_answer_outlives_vision_and_server_voice():
    from hina.core.limits import ProcessingLimits

    limits = ProcessingLimits(_env_file=None)
    assert limits.visual_result_ttl_s >= limits.vlm_timeout_s + limits.tts_timeout_s


# Cảnh báo phải nói rõ vật gì, không chỉ "vật cản".
def test_obstacle_alert_names_the_object():
    from hina.modules.objects.labels import vietnamese_name

    assert vietnamese_name("Person") == "người"
    assert vietnamese_name("dining table") == "bàn"
    assert vietnamese_name("laptop") == "máy tính xách tay"
    assert vietnamese_name("thứ lạ") == "vật cản"
