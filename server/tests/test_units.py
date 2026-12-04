import io

import pytest
from PIL import Image

from hina.ai.base import Detection, Intent
from hina.gateway.auth import AuthError, issue, verify
from hina.gateway.protocol import Kind, ProtocolError, decode_frame, encode_frame
from hina.preprocess.image import CropError, crop
from hina.safety.risk import assess

SECRET = "x" * 32


def png(w=100, h=200):
    buf = io.BytesIO()
    Image.new("RGB", (w, h), (10, 20, 30)).save(buf, format="PNG")
    return buf.getvalue()


def det(label="person", box=(0.4, 0.2, 0.6, 0.8)):
    return Detection(label, box, 0.9)


def test_frame_roundtrip_and_errors():
    assert decode_frame(encode_frame(Kind.IMAGE, 5, b"ab")) == (Kind.IMAGE, 5, b"ab")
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
    assert assess([det(box=(0.4, 0.4, 0.5, 0.5))]) is None
    alert = assess([det(box=(0.2, 0.0, 0.8, 1.0))])
    assert alert["level"] == "warning" and "distance_m" not in alert


def test_large_common_coco_obstacle_is_warned_without_claiming_distance():
    alert = assess([det("chair", box=(0.1, 0.1, 0.9, 0.9))])
    assert alert and alert["label"] == "chair" and "distance_m" not in alert


def test_intent_is_numeric_1_to_5():
    assert [i.value for i in Intent] == [1, 2, 3, 4, 5]
    assert Intent(4) is Intent.END_SESSION
    assert not hasattr(Intent, "DETECT_OBJECT") and not hasattr(Intent, "VISUAL_QUESTION")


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
