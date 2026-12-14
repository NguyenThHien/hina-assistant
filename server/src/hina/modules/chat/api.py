from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, ValidationError

from hina.core.limits import ProcessingLimits
from hina.shared.deepinfra import chat_json
from hina.shared.http import ApiInvalidResult


class GeneralResult(BaseModel):
    model_config = ConfigDict(extra="forbid")
    status: Literal["SUCCESS", "NEEDS_INFORMATION", "UNANSWERABLE", "REFUSED"]
    response_text: Annotated[str, Field(strict=True, min_length=1, max_length=8000)]


class GeneralQaApi:
    # Chia sẻ cấu hình kết nối, nhưng không dùng prompt phân loại NLU để trả lời.
    def __init__(self, http, base_url, api_key, model, limits: ProcessingLimits | None = None):
        self._http, self._base, self._key, self._model = http, base_url, api_key, model
        self._limits = limits or ProcessingLimits()

    # Chỉ gửi văn bản, kiểm soát nội dung và giới hạn thời gian toàn bộ lời gọi.
    async def answer(self, question: str) -> GeneralResult:
        body = await chat_json(
            self._http,
            self._base,
            self._key,
            self._model,
            system=(
                "Bạn là Hina. Trả lời kiến thức chung bằng tiếng Việt ngắn gọn, rõ ràng, "
                "phù hợp người khiếm thị. Không có ảnh, không suy đoán hiện trường. "
                "Tuân thủ chính sách an toàn, không bịa thông tin. Nếu thiếu dữ liệu dùng "
                "NEEDS_INFORMATION; nếu không thể trả lời dùng UNANSWERABLE; nếu từ chối "
                "dùng REFUSED. Luôn giải thích giới hạn bằng response_text. Chỉ trả JSON schema."
            ),
            user=question,
            schema=GeneralResult.model_json_schema(),
            timeout_s=self._limits.general_qa_timeout_s,
            max_tokens=self._limits.vlm_max_tokens,
            max_response_bytes=self._limits.api_max_response_bytes,
        )
        try:
            result = GeneralResult.model_validate(body)
            if not result.response_text.strip():
                raise ValueError
            return result
        except (ValueError, TypeError, ValidationError):
            raise ApiInvalidResult("Nội dung trả lời câu hỏi không hợp lệ.") from None
