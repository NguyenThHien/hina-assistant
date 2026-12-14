from pydantic import Field, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


# Tập trung các ngưỡng nghiệp vụ, đổi được trong .env. Các hạn chờ mà người dùng phải chịu
# được nới rộng hơn PDF để mạng di động và API AI chậm không biến thành lỗi.
class ProcessingLimits(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="HINA_", env_file=".env", extra="ignore")
    internet_loss_grace_s: float = Field(default=2, gt=0)
    readiness_poll_interval_s: float = Field(default=5, gt=0)
    session_request_timeout_s: float = Field(default=15, gt=0)
    session_retry_attempts: int = Field(default=2, ge=0)
    session_retry_delay_s: float = Field(default=2, gt=0)
    connection_retry_delays_s: list[float] = Field(default_factory=lambda: [1, 2, 4])
    heartbeat_interval_s: float = Field(default=2, gt=0)
    heartbeat_disabled_interval_s: float = Field(default=10, gt=0)
    heartbeat_timeout_s: float = Field(default=8, gt=0)
    session_interruption_ttl_s: float = Field(default=180, gt=0)
    device_retry_attempts: int = Field(default=2, ge=1)
    device_retry_timeout_s: float = Field(default=5, gt=0)
    safety_enable_answer_timeout_s: float = Field(default=10, gt=0)
    weak_network_after_s: float = Field(default=5, gt=0)
    network_reminder_interval_s: float = Field(default=15, gt=0)
    session_cleanup_interval_s: float = Field(default=5, gt=0)
    session_validation_audio_min_bytes: int = Field(default=320, ge=2)
    stage_timeout_s: float = Field(default=15, gt=0)
    request_timeout_s: float = Field(default=60, gt=0)
    max_audio_seconds: float = Field(default=10, gt=0)
    image_max_side: int = Field(default=1280, ge=320, le=4096)
    image_max_pixels: int = Field(default=16_000_000, ge=1)
    crop_min_side_px: int = Field(default=8, ge=1)
    tts_max_chars: int = Field(default=1000, gt=0)
    object_aliases: dict[str, str] = Field(default_factory=dict)
    asr_min_confidence: float = Field(default=0.8, ge=0, le=1)
    nlu_min_confidence: float = Field(default=0.8, ge=0, le=1)
    target_min_confidence: float = Field(default=0.8, ge=0, le=1)
    detection_min_confidence: float = Field(default=0.5, ge=0, le=1)
    ocr_min_confidence: float = Field(default=0.8, ge=0, le=1)
    duplicate_iou_threshold: float = Field(default=0.7, gt=0, le=1)
    asr_timeout_s: float = Field(default=15, gt=0)
    nlu_timeout_s: float = Field(default=15, gt=0)
    tts_timeout_s: float = Field(default=15, gt=0)
    tts_fallback_wait_timeout_s: float = Field(default=15, gt=0)
    ocr_timeout_s: float = Field(default=15, gt=0)
    detector_timeout_s: float = Field(default=15, gt=0)
    vlm_timeout_s: float = Field(default=15, gt=0)
    general_qa_timeout_s: float = Field(default=15, gt=0)
    audio_preprocess_timeout_s: float = Field(default=1, gt=0)
    image_max_age_s: float = Field(default=1, gt=0)
    image_wait_timeout_s: float = Field(default=3, gt=0)
    clarification_timeout_s: float = Field(default=8, gt=0)
    clarification_max_rounds: int = Field(default=2, ge=1)
    direction_left_boundary: float = Field(default=1 / 3, gt=0, lt=0.5)
    direction_right_boundary: float = Field(default=2 / 3, gt=0.5, lt=1)
    max_ocr_regions: int = Field(default=4096, ge=1)
    max_detections: int = Field(default=128, ge=1)
    api_max_response_bytes: int = Field(default=8 * 1024 * 1024, ge=1024)
    max_frame_bytes: int = Field(default=5 * 1024 * 1024, ge=1024)
    queue_max_requests: int = Field(default=8, ge=1)
    queue_wait_timeout_s: float = Field(default=30, gt=0)
    module_concurrency: int = Field(default=1, ge=1)
    response_status_grace_s: float = Field(default=3, gt=0)
    response_sync_timeout_s: float = Field(default=2, gt=0)
    response_chars_per_second: float = Field(default=12, gt=0)
    # Phải dài hơn phân tích ảnh cộng đọc giọng, nếu không câu trả lời bị bỏ.
    visual_result_ttl_s: float = Field(default=60, gt=0)
    safety_frame_max_age_s: float = Field(default=2, gt=0)
    # Tắt khi giọng Server quá chậm: điện thoại đọc ngay bằng giọng tiếng Việt của nó.
    server_tts_enabled: bool = True
    safety_enabled: bool = True
    safety_alert_ttl_s: float = Field(default=4, gt=0)
    # Model coco nhận ảnh 640 px; gửi lớn hơn chỉ làm chậm nhịp quét.
    safety_image_max_side: int = Field(default=640, ge=320)
    safety_min_luma: float = Field(default=15, ge=0, le=255)
    safety_max_luma: float = Field(default=245, ge=0, le=255)
    safety_hazard_labels: set[str] = {
        "person",
        "motorcycle",
        "car",
        "bicycle",
        "bus",
        "truck",
        "train",
        "chair",
        "bench",
        "couch",
        "dining table",
        "potted plant",
        "suitcase",
        "fire hydrant",
        "stairs",
        "stair",
        "pothole",
        "hole",
        "pole",
        "fence",
        # Tên lớp của model vật cản đang dùng.
        "auto",
        "bike",
        "vehicle",
        "table",
        "tree",
        "box",
        "traffic",
        "compound",
        "cow",
        "dog",
    }
    safety_frame_timeout_s: float = Field(default=1.5, gt=0)
    safety_target_fps: float = Field(default=1.5, gt=0)
    safety_medium_confirm_frames: int = Field(default=2, ge=1)
    safety_high_repeat_s: float = Field(default=2, gt=0)
    safety_medium_repeat_s: float = Field(default=5, gt=0)
    safety_lost_track_s: float = Field(default=1, gt=0)
    safety_ack_timeout_s: float = Field(default=1, gt=0)
    safety_degraded_after_s: float = Field(default=4, gt=0)
    safety_unavailable_after_s: float = Field(default=4, gt=0)
    safety_restore_after_s: float = Field(default=1, gt=0)
    safety_speech_start_timeout_s: float = Field(default=1, gt=0)
    safety_min_confidence: float = Field(default=0.5, ge=0, le=1)
    safety_track_iou: float = Field(default=0.3, gt=0, le=1)
    safety_warning_area: float = Field(default=0.12, gt=0, le=1)
    safety_high_area: float = Field(default=0.4, gt=0, le=1)
    safety_approach_growth: float = Field(default=0.15, gt=0)
    capture_interval_s: float = Field(default=0.5, gt=0)
    audio_receipt_timeout_s: float = Field(default=15, gt=0)
    vlm_max_tokens: int = Field(default=700, ge=1)
    description_min_sentences: int = Field(default=2, ge=1)
    description_max_sentences: int = Field(default=4, ge=1)

    # Không chấp nhận các cặp ngưỡng mâu thuẫn khiến phân loại hoặc kiểm tra ảnh sai.
    @model_validator(mode="after")
    def validate_ranges(self):
        if self.safety_min_luma >= self.safety_max_luma:
            raise ValueError("Ngưỡng sáng tối thiểu phải nhỏ hơn ngưỡng sáng tối đa.")
        if self.safety_warning_area >= self.safety_high_area:
            raise ValueError("Ngưỡng diện tích MEDIUM phải nhỏ hơn HIGH.")
        if self.description_min_sentences > self.description_max_sentences:
            raise ValueError("Số câu tối thiểu không được lớn hơn số câu tối đa.")
        return self
