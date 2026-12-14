"""Ghi sẵn các câu cố định bằng giọng máy chủ.

Chạy từ thư mục mobile sau khi đổi lời: python tool/generate_voice_clips.py
"""

import json
import re
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

MOBILE = Path(__file__).resolve().parents[1]
SESSION = MOBILE / "lib/modules"
OUTPUT = MOBILE / "assets/voice"
INDEX = MOBILE / "lib/modules/voice/clips.dart"

# Cảnh báo hay gặp, đúng lời máy chủ soạn (safety/tracker.py).
# Vật khác được điện thoại đọc bằng giọng của nó, vẫn phát ngay.
ALERTS = [
    f"{level}, có {name} ở {direction}."
    for name in ("người", "ghế", "bàn", "xe máy", "xe đạp", "ô tô", "con chó")
    for level in ("Cảnh báo", "Chú ý")
    for direction in ("bên trái", "bên phải", "phía trước")
]


# Đọc .env của server; giá trị chỉ dùng để gọi API, không in ra.
def server_env() -> dict[str, str]:
    env = {}
    for line in (MOBILE.parent / "server/.env").read_text(encoding="utf-8-sig").splitlines():
        key, separator, value = line.partition("=")
        if separator:
            env[key.strip()] = value.strip().strip("\"'")
    return env


# Lấy lời từ hằng số thông báo và bảng lỗi của App, tránh chép tay.
def phrases() -> list[str]:
    def source(name: str) -> str:
        return re.sub(r"'\s*\n\s*'", "", (SESSION / name).read_text(encoding="utf-8"))

    messages = re.findall(r"const \w+ =\s*'([^']+)';", source("session/messages.dart"))
    errors = re.findall(r"=>\s*'([^'$]+[.])'", source("request/service.dart"))
    return list(dict.fromkeys(messages + errors + ALERTS))


def main() -> None:
    env = server_env()
    url = env.get("BASE_URL", "https://api.deepinfra.com").rstrip("/") + "/v1/openai/audio/speech"
    OUTPUT.mkdir(parents=True, exist_ok=True)

    def record(item: tuple[int, str]) -> None:
        number, text = item
        body = {"model": env["TTS_MODEL"], "voice": env["VOICE_ID"], "input": text, "response_format": "mp3"}
        request = urllib.request.Request(
            url,
            data=json.dumps(body).encode(),
            headers={"Authorization": "Bearer " + env["DEEPINFRA_API_KEY"], "Content-Type": "application/json"},
        )
        with urllib.request.urlopen(request, timeout=90) as response:
            (OUTPUT / f"{number:02}.mp3").write_bytes(response.read())

    texts = phrases()
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(record, enumerate(texts, 1)))
    for stale in OUTPUT.glob("*.mp3"):
        if int(stale.stem) > len(texts):
            stale.unlink()

    entries = "".join(f"  '{text}':\n      'voice/{number:02}.mp3',\n" for number, text in enumerate(texts, 1))
    INDEX.write_text(
        "// Sinh bởi tool/generate_voice_clips.py, không sửa tay.\n\n"
        "/// Câu cố định đã ghi sẵn bằng giọng máy chủ, phát được ngay cả khi mất mạng.\n"
        f"const voiceClips = <String, String>{{\n{entries}}};\n",
        encoding="utf-8",
    )
    print(f"{len(texts)} câu đã ghi vào {OUTPUT}")


if __name__ == "__main__":
    main()
