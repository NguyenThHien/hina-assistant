import asyncio
import io
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest
from PIL import Image

from hina.core.limits import ProcessingLimits
from hina.modules.objects.api import Detection
from hina.modules.reading.api import OcrRegion, OcrResult
from hina.modules.reading.service import ReadText


# Tạo ảnh thật để các kiểm tra cắt ảnh không phụ thuộc mock.
def image():
    data = io.BytesIO()
    Image.new("RGB", (100, 100), "white").save(data, "JPEG")
    return data.getvalue()


# Tạo vùng chữ theo thứ tự bố cục do OCR cung cấp.
def region(text="Sữa", score=0.9, order=0, box=(0.1, 0.1, 0.5, 0.2)):
    return OcrRegion(text=text, confidence=score, order=order, box=box, break_after="SPACE")


# Chạy pipeline thật với hai API giả lập có dữ liệu xác định.
def read(regions, targets=None, target=None):
    ocr = SimpleNamespace(read=AsyncMock(return_value=OcrResult(regions=regions)))
    detector = SimpleNamespace(detect=AsyncMock(return_value=targets or []))
    result = asyncio.run(
        ReadText(ocr, detector, ProcessingLimits(_env_file=None)).read(image(), target, "Đọc chữ")
    )
    return result, ocr, detector


# Không tìm thấy đồ vật phải kết thúc; tuyệt đối không đọc toàn ảnh thay thế.
def test_missing_target_never_calls_ocr():
    text, ocr, _ = read([region()], target="hộp sữa")
    assert "chưa xác định được hộp sữa" in text
    ocr.read.assert_not_awaited()


# Không tự lựa chọn ứng viên điểm cao nhất khi nhiều đối tượng cùng phù hợp.
def test_multiple_targets_do_not_choose_highest_score():
    text, ocr, _ = read(
        [region()],
        [Detection("hộp sữa", (0, 0, 0.4, 0.8), 0.95), Detection("hộp sữa", (0.6, 0, 1, 0.8), 0.9)],
        "hộp sữa",
    )
    assert "nhiều hộp sữa" in text
    ocr.read.assert_not_awaited()


# Chấp nhận đúng ngưỡng và chỉ gửi vùng đã cắt đến OCR.
def test_target_threshold_accepts_equality_and_crops():
    text, ocr, detector = read([region()], [Detection("hộp sữa", (0, 0, 0.5, 0.5), 0.8)], "hộp sữa")
    assert text == "Sữa"
    assert ocr.read.await_args.args[0] != image()
    detector.detect.assert_awaited_once()


# Vùng nằm ngoài ảnh không được âm thầm ép vào biên.
def test_invalid_target_box_is_crop_error():
    text, ocr, _ = read([region()], [Detection("hộp sữa", (-1, 0, 0.5, 0.5), 0.9)], "hộp sữa")
    assert "hình ảnh rõ ràng" in text
    ocr.read.assert_not_awaited()


# Người nghe không phải chịu cùng một câu lặp lại cho từng dòng mờ liền nhau.
def test_consecutive_unclear_lines_are_announced_once():
    text, _, _ = read(
        [region("Sữa", order=0, box=(0.1, 0.1, 0.5, 0.2))]
        + [region(f"mờ {i}", 0.5, i, (0.1, i / 10 + 0.1, 0.5, i / 10 + 0.15)) for i in range(1, 4)]
        + [region("Hết", order=4, box=(0.1, 0.8, 0.5, 0.9))]
    )
    assert text.count("Đoạn chữ không đọc rõ") == 1
    assert "Sữa" in text and "Hết" in text


# Giữ chữ lặp ở vị trí khác; chỉ loại bản sao cùng nội dung và cùng vùng.
def test_partial_result_and_positional_dedup_preserve_layout():
    text, _, _ = read(
        [
            region("A", order=0),
            region("A", order=1),
            region("mờ", 0.7, 2, (0.1, 0.3, 0.5, 0.4)),
            region("A", 0.8, 3, (0.1, 0.5, 0.5, 0.6)),
        ]
    )
    assert text.startswith("Hina chỉ đọc được một phần nội dung văn bản")
    assert text.count("Đoạn chữ không đọc rõ") == 1
    assert text.split().count("A") == 2


@pytest.mark.parametrize("target", [None, "hộp sữa"])
# Phân biệt không có vùng chữ với có chữ nhưng không nhận diện đủ tin cậy.
def test_empty_and_unreadable_have_different_messages(target):
    targets = [Detection("hộp sữa", (0, 0, 1, 1), 0.9)]
    empty, _, _ = read([], targets, target)
    unreadable, _, _ = read([region(score=0.79)], targets, target)
    assert "chưa phát hiện được chữ" in empty
    assert "phát hiện có chữ nhưng chưa đọc rõ" in unreadable


# Người dùng chỉ nghe câu xin lỗi; người vận hành cần biết vì sao không đọc được.
def test_reading_failure_is_logged_with_its_cause(caplog):
    from hina.modules.reading.api import OcrError
    from hina.modules.reading.service import OCR_UNAVAILABLE, ReadText

    async def read(_image):
        raise OcrError("OCR_TIMEOUT")

    buffer = io.BytesIO()
    Image.new("RGB", (64, 64), "white").save(buffer, "JPEG")
    pipeline = ReadText(SimpleNamespace(read=read), None, ProcessingLimits(_env_file=None))
    assert asyncio.run(pipeline.read(buffer.getvalue(), None, "đọc chữ")) == OCR_UNAVAILABLE
    assert "OCR_TIMEOUT" in caplog.text
