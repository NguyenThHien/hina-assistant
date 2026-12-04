import httpx

from hina.ai.asr.phowhisper import PhoWhisperASR
from hina.ai.base import AiServices
from hina.ai.detection.ppocr import PpocrTextDetector
from hina.ai.detection.yolo import YoloDetector
from hina.ai.nlu.http import HttpNLU
from hina.ai.ocr.vietocr import VietOCR
from hina.ai.tts.mms import MmsTTS
from hina.ai.vlm.smolvlm import SmolVLM
from hina.config import Settings


# Nối gateway với các model thật; tách YOLO tìm vật khỏi YOLO cảnh báo.
def build_services(settings: Settings, http: httpx.AsyncClient) -> AiServices:
    key = settings.model_api_key.get_secret_value()
    if not key.strip():
        raise ValueError("Cần cấu hình HINA_MODEL_API_KEY trong .env.")
    return AiServices(
        asr=PhoWhisperASR(
            http,
            settings.phowhisper_url,
            key,
            settings.asr_timeout_s,
        ),
        nlu=HttpNLU(http, settings.nlu_url, settings.nlu_timeout_s),
        ocr=VietOCR(
            http,
            settings.vietocr_url,
            key,
            settings.ocr_timeout_s,
        ),
        detector=YoloDetector(http, settings.yolo_url, key, settings.detector_timeout_s, settings.yolo_conf),
        text_detector=PpocrTextDetector(
            http,
            settings.ppocr_url,
            key,
            settings.ocr_timeout_s,
        ),
        target_detector=YoloDetector(
            http, settings.target_detector_url, key, settings.detector_timeout_s, settings.yolo_conf
        ),
        vlm=SmolVLM(
            http,
            settings.smolvlm_url,
            key,
            settings.smolvlm_max_tokens,
        ),
        tts=MmsTTS(http, settings.mms_url, key),
    )
