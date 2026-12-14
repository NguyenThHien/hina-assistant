from collections.abc import Collection

from hina.shared.text import normalize_words


# Phân loại Có/Không bằng từ khóa riêng của từng luồng; câu chưa rõ không là đồng ý.
def match_confirmation(text: str, affirmative: Collection[str], negative: Collection[str]) -> bool | None:
    words = normalize_words(text)
    if words in affirmative:
        return True
    if words in negative:
        return False
    return None
