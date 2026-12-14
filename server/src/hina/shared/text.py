import re
import unicodedata


# Bỏ dấu và dấu câu để so khớp câu nói, nhãn vật.
def normalize_words(text: str) -> str:
    decomposed = unicodedata.normalize("NFD", text.casefold().replace("đ", "d"))
    plain = "".join(c for c in decomposed if not unicodedata.combining(c))
    return " ".join(re.sub(r"[^a-z0-9 ]", " ", plain).split())
