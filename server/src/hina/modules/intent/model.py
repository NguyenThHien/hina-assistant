from enum import StrEnum
from typing import Annotated

from pydantic import BaseModel, ConfigDict, Field, StrictInt, field_validator, model_validator

from hina.shared.validation import Confidence


class NluError(Exception):
    # Chỉ công bố thông báo cố định, không lộ nội dung lỗi nhà cung cấp.
    def __init__(self, code: str) -> None:
        self.code = code
        self.message = {
            "NLU_INVALID_RESULT": "Hina không thể xử lý yêu cầu vừa rồi. Bạn vui lòng nói lại.",
            "NLU_CLARIFICATION_FAILED": "Hina chưa hiểu rõ yêu cầu của bạn. Bạn vui lòng đưa ra yêu cầu mới.",
            "TARGET_CLARIFICATION_FAILED": (
                "Hina chưa xác định được đồ vật bạn muốn hỏi. Bạn vui lòng đưa ra yêu cầu mới."
            ),
            "UNSUPPORTED_INTENT": "Hina chưa hỗ trợ yêu cầu này. Bạn vui lòng đưa ra yêu cầu khác.",
        }.get(code, "Hina tạm thời không thể xử lý yêu cầu. Bạn vui lòng thử lại sau.")
        super().__init__(self.message)


class Intent(StrEnum):
    READ_TEXT = "READ_TEXT"
    OBJECT_QUERY = "OBJECT_QUERY"
    DESCRIBE_SCENE = "DESCRIBE_SCENE"
    SCENE_QA = "SCENE_QA"
    DETAIL_QA = "DETAIL_QA"
    GENERAL_QA = "GENERAL_QA"
    UNKNOWN = "UNKNOWN"


class Scope(StrEnum):
    FULL_IMAGE = "FULL_IMAGE"
    OBJECT = "OBJECT"
    SCENE = "SCENE"
    NONE = "NONE"


class TargetStatus(StrEnum):
    NO_TARGET = "NO_TARGET"
    IDENTIFIED = "IDENTIFIED"
    CANDIDATE = "CANDIDATE"
    MISSING = "MISSING"
    AMBIGUOUS = "AMBIGUOUS"
    USER_CONFIRMED = "USER_CONFIRMED"
    IMPLICIT_ACCEPTED = "IMPLICIT_ACCEPTED"


class NluIntent(BaseModel):
    model_config = ConfigDict(extra="forbid")

    intent: Intent
    intent_confidence: Confidence
    scope: Scope
    target_obj: Annotated[str, Field(strict=True, min_length=1, max_length=500)] | None
    target_confidence: Confidence | None
    target_status: TargetStatus
    query: Annotated[str, Field(strict=True, min_length=1, max_length=4000)]

    # Loại chuỗi trắng và chuẩn hóa khoảng trắng ngoài cùng.
    @field_validator("target_obj", "query")
    @classmethod
    def nonblank(cls, value: str | None) -> str | None:
        if value is not None:
            value = value.strip()
            if not value:
                raise ValueError("Nội dung không được để trống.")
        return value

    # Kiểm tra phạm vi và giữ trạng thái thiếu đích cho bước làm rõ.
    @model_validator(mode="after")
    def consistent_target(self) -> "NluIntent":
        scopes = {
            Intent.READ_TEXT: {Scope.FULL_IMAGE, Scope.OBJECT},
            Intent.OBJECT_QUERY: {Scope.OBJECT},
            Intent.DESCRIBE_SCENE: {Scope.SCENE},
            Intent.SCENE_QA: {Scope.SCENE},
            Intent.DETAIL_QA: {Scope.FULL_IMAGE, Scope.OBJECT},
            Intent.GENERAL_QA: {Scope.NONE},
            Intent.UNKNOWN: {Scope.NONE},
        }
        if self.scope not in scopes[self.intent]:
            raise ValueError("Ý định và phạm vi không khớp.")
        has_scene_target = self.scope == Scope.SCENE and self.target_status != TargetStatus.NO_TARGET
        if self.scope != Scope.OBJECT and not has_scene_target:
            if (
                self.target_obj is not None
                or self.target_confidence is not None
                or self.target_status != TargetStatus.NO_TARGET
            ):
                raise ValueError("Phạm vi này không có đối tượng.")
        elif self.target_status in {TargetStatus.MISSING, TargetStatus.AMBIGUOUS}:
            if self.target_obj is not None or self.target_confidence is not None:
                raise ValueError("Đối tượng chưa rõ không được chứa thông tin ứng viên.")
        elif self.target_status == TargetStatus.NO_TARGET:
            if (
                self.intent != Intent.OBJECT_QUERY
                or self.target_obj is not None
                or self.target_confidence is not None
            ):
                raise ValueError("Yêu cầu phải có đối tượng.")
        else:
            if self.target_obj is None or self.target_confidence is None:
                raise ValueError("Phải có đối tượng và độ tin cậy.")
        return self


class NluResult(BaseModel):
    model_config = ConfigDict(extra="forbid")

    request_id: Annotated[StrictInt, Field(gt=0)]
    intents: Annotated[list[NluIntent], Field(min_length=1, max_length=8, strict=True)]
