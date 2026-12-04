# Chỉ nạp thư viện AI khi chạy mô hình tương ứng.

import hashlib
import io
import shutil
import tempfile
import wave
from pathlib import Path
from urllib.request import urlopen

from PIL import Image


# Chỉ lưu trọng số VietOCR hoàn chỉnh để tránh dùng tệp tải dở.
def cache_ocr_weights(url: str, directory: Path) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    destination = directory / f"{hashlib.sha256(url.encode()).hexdigest()[:16]}.pth"
    if destination.is_file():
        return destination
    partial = None
    try:
        with tempfile.NamedTemporaryFile(dir=directory, suffix=".part", delete=False) as output:
            partial = Path(output.name)
            with urlopen(url, timeout=30) as source:
                shutil.copyfileobj(source, output)
        partial.replace(destination)
    finally:
        if partial is not None:
            partial.unlink(missing_ok=True)
    return destination


# Chuyển API từng thư viện sang hợp đồng JSON/WAV dùng bởi gateway.
class PretrainedModel:
    # Import riêng framework cần dùng rồi tải pretrained model trong worker.
    def __init__(self, settings):
        self.settings = settings
        kind, device = settings.kind, settings.device
        if kind != "text" and device == "cpu":
            import torch

            torch.set_num_threads(settings.cpu_threads)
        if kind == "text":
            from paddleocr import TextDetection

            self.model = TextDetection(
                model_name=settings.text_model, device=device, enable_mkldnn=settings.paddle_mkldnn
            )
        elif kind == "objects":
            from ultralytics import YOLO

            self.model = YOLO(settings.objects_model)
        elif kind == "ocr":
            from vietocr.tool.config import Cfg
            from vietocr.tool.predictor import Predictor

            config = Cfg.load_config_from_name(settings.ocr_model)
            config["device"] = device
            config["cnn"]["pretrained"] = False
            if config["weights"].startswith(("https://", "http://")):
                config["weights"] = str(cache_ocr_weights(config["weights"], settings.cache_dir))
            self.model = Predictor(config)
        elif kind == "asr":
            from transformers import pipeline

            self.model = pipeline("automatic-speech-recognition", model=settings.asr_model, device=device)
        elif kind == "vlm":
            from transformers import AutoModelForVision2Seq, AutoProcessor

            self.processor = AutoProcessor.from_pretrained(settings.vlm_model)
            self.model = (
                AutoModelForVision2Seq.from_pretrained(settings.vlm_model, _attn_implementation="eager")
                .to(device)
                .eval()
            )
        elif kind == "tts":
            from transformers import AutoTokenizer, VitsModel

            self.processor = AutoTokenizer.from_pretrained(settings.tts_model)
            self.model = VitsModel.from_pretrained(settings.tts_model).to(device).eval()

    # Chạy input đã xác thực, trả tọa độ pixel, văn bản hoặc WAV PCM16.
    def infer(self, payload):
        kind = self.settings.kind
        if kind == "asr":
            import numpy as np

            with wave.open(io.BytesIO(payload["audio"]), "rb") as wav:
                audio = np.frombuffer(wav.readframes(wav.getnframes()), dtype="<i2").astype("float32")
            output = self.model(
                {"raw": audio / 32768.0, "sampling_rate": 16000},
                generate_kwargs={"language": "vi", "task": "transcribe"},
            )
            return {"text": output["text"].strip()}
        if kind == "tts":
            import numpy as np
            import torch

            inputs = self.processor(payload["text"], return_tensors="pt").to(self.settings.device)
            with torch.inference_mode():
                audio = self.model(**inputs).waveform.squeeze().cpu().numpy()
            pcm = (np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes()
            output = io.BytesIO()
            with wave.open(output, "wb") as wav:
                wav.setparams((1, 2, self.model.config.sampling_rate, 0, "NONE", ""))
                wav.writeframes(pcm)
            return output.getvalue()
        image = Image.open(io.BytesIO(payload["image"])).convert("RGB")
        if kind == "ocr":
            return {"text": self.model.predict(image).strip()}
        if kind == "objects":
            result = self.model.predict(
                image, conf=payload["conf"], device=self.settings.device, verbose=False
            )[0]
            boxes = [
                {
                    "name": result.names[int(box.cls.item())],
                    "confidence": float(box.conf.item()),
                    "box": box.xyxy[0].tolist(),
                }
                for box in result.boxes
            ]
            return {"width": image.width, "height": image.height, "boxes": boxes}
        if kind == "text":
            import numpy as np

            # Paddle nhận mảng ảnh theo thứ tự màu BGR.
            result = next(iter(self.model.predict(np.asarray(image)[:, :, ::-1].copy(), batch_size=1)))
            boxes = [
                {"polygon": polygon.tolist(), "score": float(score)}
                for polygon, score in zip(result["dt_polys"], result["dt_scores"], strict=True)
            ]
            return {"width": image.width, "height": image.height, "boxes": boxes}
        if kind == "vlm":
            import torch

            messages = [
                {"role": "user", "content": [{"type": "image"}, {"type": "text", "text": payload["prompt"]}]}
            ]
            prompt = self.processor.apply_chat_template(messages, add_generation_prompt=True)
            # Một ảnh 512 px thay cho nhiều ô 2048 px để giảm tải CPU và bộ nhớ.
            inputs = self.processor(
                text=prompt,
                images=[image],
                return_tensors="pt",
                do_image_splitting=False,
                size={"longest_edge": self.settings.vlm_image_size},
            ).to(self.settings.device)
            with torch.inference_mode():
                ids = self.model.generate(**inputs, max_new_tokens=payload["max_new_tokens"], do_sample=False)
            answer = self.processor.batch_decode(
                ids[:, inputs["input_ids"].shape[1] :], skip_special_tokens=True
            )[0]
            return {"answer": answer.strip()}
        raise ValueError(f"Loại mô hình không được hỗ trợ: {kind}")
