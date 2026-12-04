"""Chạy endpoint với trọng số thật; lưu kết quả vào thư mục kiểm tra đã được gitignore."""

import argparse
import io
import json
import os
import secrets
import time
import wave
from pathlib import Path
from urllib.request import urlopen

from fastapi.testclient import TestClient
from PIL import Image, ImageDraw, ImageFont

from hina.ai.base import Detection
from hina.model_api.main import create_app
from hina.model_api.settings import ModelSettings
from hina.safety.risk import assess

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "server/.runtime-check"
os.environ.setdefault("HF_HOME", str(ROOT / ".cache/huggingface"))
os.environ.setdefault("TORCH_HOME", str(ROOT / ".cache/torch"))
os.environ.setdefault("YOLO_CONFIG_DIR", str(ROOT / ".cache/ultralytics"))
os.environ.setdefault("OMP_NUM_THREADS", "4")
os.environ.setdefault("MKL_NUM_THREADS", "4")

KINDS = ("tts", "asr", "objects", "ocr", "text", "vlm")
PATHS = dict(
    zip(
        KINDS,
        ("/tts", "/transcribe", "/detect", "/recognize", "/detect", "/chat"),
        strict=True,
    )
)


def image_for(kind: str) -> bytes:
    """Dùng biển chữ tự tạo cho OCR và ảnh mẫu chính thức của YOLO cho cảnh vật."""
    if kind in {"ocr", "text"}:
        image = Image.new("RGB", (600, 150), "white")
        font_path = Path("C:/Windows/Fonts/arial.ttf")
        font = (
            ImageFont.truetype(str(font_path), 52) if font_path.exists() else ImageFont.load_default(size=52)
        )
        ImageDraw.Draw(image).text((35, 35), "NHÀ THUỐC", fill="black", font=font)
        output = io.BytesIO()
        image.save(output, "PNG")
        (OUTPUT / "sign.png").write_bytes(output.getvalue())
        return output.getvalue()
    sample = OUTPUT / "bus.jpg"
    if not sample.exists():
        with urlopen("https://ultralytics.com/images/bus.jpg", timeout=60) as response:
            sample.write_bytes(response.read())
    return sample.read_bytes()


def run(kind: str) -> dict:
    """Nạp một model, gọi API thật và kiểm tra cấu trúc kết quả trước khi giải phóng bộ nhớ."""
    key = secrets.token_urlsafe(32)
    settings = ModelSettings(
        _env_file=None,
        kind=kind,
        device="cpu",
        api_key=key,
        warmup_on_start=True,
        inference_timeout_s=600,
        cache_dir=ROOT / ".cache/hina-models",
        objects_model=str(ROOT / ".cache/hina-models/yolo11n.pt"),
    )
    settings.cache_dir.mkdir(parents=True, exist_ok=True)
    started = time.perf_counter()
    with TestClient(create_app(settings)) as http:
        loaded = time.perf_counter()
        headers = {"X-API-Key": key}
        if kind == "tts":
            response = http.post(PATHS[kind], headers=headers, json={"text": "Xin chào, tôi là Hina."})
        elif kind == "asr":
            audio = OUTPUT / "speech.wav"
            if not audio.exists():
                raise RuntimeError("Chạy kiểm tra TTS trước để tạo âm thanh đầu vào.")
            response = http.post(
                PATHS[kind],
                headers=headers,
                files={"file": ("speech.wav", audio.read_bytes())},
            )
        else:
            data = {
                "prompt": "Describe this image briefly in one sentence.",
                "max_new_tokens": "24",
            }
            response = http.post(
                PATHS[kind],
                headers=headers,
                files={"file": ("image.png", image_for(kind))},
                data=data if kind == "vlm" else {},
            )
        response.raise_for_status()
        result = {
            "kind": kind,
            "status": "ok",
            "load_s": round(loaded - started, 2),
            "inference_s": round(time.perf_counter() - loaded, 2),
        }
        if kind == "tts":
            with wave.open(io.BytesIO(response.content), "rb") as audio:
                result["duration_s"] = round(audio.getnframes() / audio.getframerate(), 2)
                assert audio.getnframes() > 0 and audio.getframerate() == 16000
            (OUTPUT / "speech.wav").write_bytes(response.content)
        else:
            result["output"] = response.json()
            if kind in {"asr", "ocr"}:
                assert result["output"]["text"].strip()
            elif kind in {"objects", "text"}:
                assert result["output"]["boxes"]
                if kind == "objects":
                    output = result["output"]
                    detections = [
                        Detection(
                            item["name"],
                            tuple(
                                value / (output["width"] if index % 2 == 0 else output["height"])
                                for index, value in enumerate(item["box"])
                            ),
                            item["confidence"],
                        )
                        for item in output["boxes"]
                    ]
                    result["safety"] = assess(detections)
                    assert result["safety"]["level"] == "warning"
                    assert "distance_m" not in result["safety"]
            else:
                assert result["output"]["answer"].strip()
                vietnamese = http.post(
                    PATHS[kind],
                    headers=headers,
                    files={"file": ("bus.jpg", image_for(kind))},
                    data={
                        "prompt": "Mô tả ảnh bằng tiếng Việt.",
                        "max_new_tokens": "24",
                    },
                )
                vietnamese.raise_for_status()
                result["vietnamese_prompt_output"] = vietnamese.json()
        return result


def main() -> None:
    """Lưu kết quả từng lần chạy để có thể kiểm chứng lại mà không tạo tài liệu thừa."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kind", choices=KINDS)
    kind = parser.parse_args().kind
    OUTPUT.mkdir(parents=True, exist_ok=True)
    report = OUTPUT / "results.json"
    results = json.loads(report.read_text(encoding="utf-8")) if report.exists() else {}
    try:
        results[kind] = run(kind)
    except Exception as error:
        results[kind] = {
            "kind": kind,
            "status": "error",
            "error": f"{type(error).__name__}: {error}",
        }
        raise
    finally:
        report.write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding="utf-8")
        print(json.dumps(results[kind], ensure_ascii=True), flush=True)


if __name__ == "__main__":
    main()
