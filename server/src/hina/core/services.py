import httpx

from hina.core.contracts import AiServices
from hina.core.settings import Settings
from hina.modules.chat.api import GeneralQaApi
from hina.modules.intent.api import NluApi
from hina.modules.objects.api import DetectionApi
from hina.modules.objects.finder import TargetDetectionApi
from hina.modules.objects.translator import TargetTranslator
from hina.modules.reading.api import OcrApi
from hina.modules.scene.api import VlmApi
from hina.modules.speech.asr_api import AsrApi
from hina.modules.speech.tts_api import TtsApi


# Khởi tạo client API riêng cho từng nhiệm vụ, dùng chung cấu hình và kết nối HTTP.
def build_services(settings: Settings, http: httpx.AsyncClient) -> AiServices:
    return AiServices(
        asr=AsrApi(http, settings.deepgram_api_key.get_secret_value(), settings.asr_timeout_s),
        nlu=NluApi(
            http,
            settings.deepinfra_base_url,
            settings.deepinfra_api_key.get_secret_value(),
            settings.nlu_model,
            settings.nlu_timeout_s,
            settings.target_min_confidence,
        ),
        general_qa=GeneralQaApi(
            http,
            settings.deepinfra_base_url,
            settings.deepinfra_api_key.get_secret_value(),
            settings.nlu_model,
            settings,
        ),
        ocr=OcrApi(
            http,
            settings.deepinfra_base_url,
            settings.deepinfra_api_key.get_secret_value(),
            settings.ocr_model or settings.nlu_model,
            settings.ocr_timeout_s,
            # Chữ nhỏ trên nhãn: model mô tả ảnh đọc được khi model chính không thấy.
            backup=settings.image_model,
        ),
        safety_detector=DetectionApi(
            http,
            settings.roboflow_api_key.get_secret_value(),
            settings.safety_api_url,
            settings.safety_model_id,
            timeout_s=settings.safety_frame_timeout_s,
            limits=settings,
        ),
        target_finder=TargetDetectionApi(
            http,
            settings.roboflow_api_key.get_secret_value(),
            settings.detection_api_url,
            translator=TargetTranslator(
                http,
                settings.deepinfra_base_url,
                settings.deepinfra_api_key.get_secret_value(),
                settings.nlu_model,
                settings,
            ),
            limits=settings,
        ),
        object_detector=DetectionApi(
            http,
            settings.roboflow_api_key.get_secret_value(),
            settings.detection_api_url,
            settings.detection_model_id,
            limits=settings,
        ),
        vlm=VlmApi(
            http,
            settings.deepinfra_base_url,
            settings.deepinfra_api_key.get_secret_value(),
            settings.image_model,
            settings,
        ),
        tts=TtsApi(
            http,
            settings.deepinfra_base_url,
            settings.deepinfra_api_key.get_secret_value(),
            settings.tts_model,
            settings.tts_voice_id.get_secret_value(),
            settings.tts_timeout_s,
            settings.tts_max_chars,
        ),
    )
