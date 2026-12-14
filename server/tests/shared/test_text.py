import pytest

from hina.shared.confirm import match_confirmation
from hina.shared.text import normalize_words


# Từ khóa phụ thuộc tác vụ: bật cảnh báo không đồng nghĩa với xác nhận kết thúc.
@pytest.mark.parametrize(
    "text,expected", [("ĐỒNG Ý!", True), ("Không đồng ý", False), ("", None), ("bật", None)]
)
def test_confirmation_preserves_context_and_unknown(text, expected):
    assert match_confirmation(text, {"co", "dong y"}, {"khong", "khong dong y"}) is expected


# Dùng cùng chuẩn hóa dấu, dấu câu và khoảng trắng cho các khối nhận giọng nói.
def test_normalize_vietnamese_words():
    assert normalize_words("  Đọc CHỮ, trên chai đỏ!  ") == "doc chu tren chai do"
