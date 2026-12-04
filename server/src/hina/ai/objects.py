# Ánh xạ tên vật tiếng Việt sang nhãn COCO của mô hình phát hiện.

import re
import unicodedata

OBJECT_ALIASES = {
    "chai": "bottle",
    "lo thuoc": "bottle",
    "coc": "cup",
    "ly": "cup",
    "ghe": "chair",
    "ban": "dining table",
    "sach": "book",
    "dien thoai": "cell phone",
    "nguoi": "person",
    "xe may": "motorcycle",
    "xe dap": "bicycle",
    "o to": "car",
    "xe buyt": "bus",
    "xe tai": "truck",
    "chau cay": "potted plant",
    "ti vi": "tv",
    "bien bao dung": "stop sign",
    "den giao thong": "traffic light",
}


# Bỏ dấu và dấu câu để so khớp câu nói, nhãn vật.
def normalize_words(text: str) -> str:
    decomposed = unicodedata.normalize("NFD", text.casefold().replace("đ", "d"))
    plain = "".join(c for c in decomposed if not unicodedata.combining(c))
    return " ".join(re.sub(r"[^a-z0-9 ]", " ", plain).split())


# Tìm nhãn tương ứng với tên vật được yêu cầu.
def target_labels(target: str, aliases: dict[str, str] | None = None) -> set[str]:
    phrase = normalize_words(target)
    mapping = OBJECT_ALIASES | (aliases or {})
    matches = {label for name, label in mapping.items() if f" {name} " in f" {phrase} "}
    return matches | {target.strip().casefold()}
