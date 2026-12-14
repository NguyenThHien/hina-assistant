import re
from dataclasses import dataclass

from hina.core.limits import ProcessingLimits
from hina.modules.intent.model import Intent, NluError, NluIntent, NluResult, TargetStatus
from hina.shared.confirm import match_confirmation
from hina.shared.text import normalize_words

_YES = {"dong y", "dung", "dung roi", "phai", "phai roi", "vang", "co", "chinh xac"}
_NO = {"khong", "khong dung", "khong phai", "sai", "khong dong y"}
_ORDINARY_TARGETS = {"hop sua", "chai nuoc", "chai nuoc suoi", "hop banh", "coc", "ly", "ghe", "ban"}
_DEPENDENT = {"sau do", "vua tim", "cai do", "vat do", "dua tren", "ket qua truoc"}


@dataclass
class DialogueAction:
    dialogue: "NluDialogue"
    result: NluResult | None = None
    prompt: dict | None = None
    partial: dict | None = None


# Kiểm tra cụm từ đầy đủ để không nhầm một phần tên vật với thông tin nhạy cảm.
def _contains(text: str, phrases: set[str]) -> bool:
    normalized = f" {normalize_words(text)} "
    return any(f" {phrase} " in normalized for phrase in phrases)


# Nhận diện cùng một tác vụ qua các lượt bổ sung, giữ xác nhận đã có của người dùng.
def intent_key(item: NluIntent) -> tuple:
    target = normalize_words(item.target_obj or "")
    identity = item.intent, item.scope, target
    if item.intent in {Intent.READ_TEXT, Intent.DESCRIBE_SCENE}:
        return identity
    return identity + (normalize_words(item.query),)


class NluDialogue:
    # Chỉ giữ trạng thái hội thoại trong kết nối hiện tại, không lưu bản chép ra đĩa.
    def __init__(
        self,
        request_id: int,
        text: str,
        image: bytes | None = None,
        *,
        limits: ProcessingLimits | None = None,
    ) -> None:
        self._limits = limits or ProcessingLimits()
        self.request_id, self.original, self.image = request_id, text, image
        self.accepted: list[NluIntent] = []
        self.unresolved: list[NluIntent] = []
        self.rejected: list[str] = []
        self.rounds = 0
        self.waiting: NluIntent | None = None
        self.prompt_type: str | None = None
        self.history: list[str] = []
        self.completed: dict[tuple, str] = {}
        self.completed_times: dict[tuple, float] = {}

    # Mở lại đúng tác vụ có đối tượng mơ hồ, giữ kết quả độc lập đã xử lý.
    def reopen_target(self, item: NluIntent, message: str) -> DialogueAction:
        self.accepted = [prior for prior in self.accepted if intent_key(prior) != intent_key(item)]
        unresolved = item.model_copy(
            update={"target_obj": None, "target_confidence": None, "target_status": TargetStatus.AMBIGUOUS}
        )
        self.unresolved.append(unresolved)
        action = self._next()
        if action.prompt:
            action.prompt["message"] = message
        return action

    # Ghép phản hồi có giới hạn với câu gốc để NLU có đủ ngữ cảnh phân tích lại.
    def input_text(self, response: str) -> str:
        self.history.append(response)
        return self.original + "\nThông tin người dùng bổ sung:\n" + "\n".join(self.history)

    # Chỉ một tác vụ có ý định và đối tượng đã rõ mới được đưa sang điều phối.
    def _is_ready(self, item: NluIntent) -> bool:
        if item.intent_confidence < self._limits.nlu_min_confidence or item.intent == Intent.UNKNOWN:
            return False
        if item.target_status in {TargetStatus.MISSING, TargetStatus.AMBIGUOUS}:
            return False
        if item.target_obj is None:
            return item.target_status == TargetStatus.NO_TARGET
        return item.target_status in {TargetStatus.USER_CONFIRMED, TargetStatus.IMPLICIT_ACCEPTED} or (
            item.target_confidence is not None
            and item.target_confidence >= self._limits.target_min_confidence
        )

    # Giữ các phần hợp lệ; các phần còn thiếu được hỏi lại thay vì tự suy đoán.
    def apply(self, result: NluResult) -> DialogueAction:
        if result.request_id != self.request_id:
            raise NluError("NLU_INVALID_RESULT")
        incoming = {intent_key(item) for item in result.intents}
        waiting_key = intent_key(self.waiting) if self.waiting else None
        remaining = [
            item
            for item in self.unresolved
            if intent_key(item) not in incoming and intent_key(item) != waiting_key
        ]
        known = {intent_key(item) for item in self.accepted}
        for item in result.intents:
            if intent_key(item) in known:
                continue
            if self._is_ready(item):
                self.accepted.append(item)
                known.add(intent_key(item))
            elif item.intent == Intent.UNKNOWN and item.intent_confidence >= self._limits.nlu_min_confidence:
                if item.query not in self.rejected:
                    self.rejected.append(item.query)
            else:
                remaining.append(item)
        self.unresolved = remaining
        return self._next()

    # Chọn câu hỏi đúng loại và chỉ cho phép tối đa hai lượt làm rõ trong một yêu cầu.
    def _next(self) -> DialogueAction:
        self.waiting = None
        self.prompt_type = None
        if not self.unresolved:
            return self._complete()
        if self.rounds >= self._limits.clarification_max_rounds:
            return self._complete(failed=True)
        item = self.unresolved[0]
        if item.intent_confidence < self._limits.nlu_min_confidence:
            kind = "INTENT_CLARIFICATION_REQUIRED"
            message = "Bạn muốn Hina đọc chữ, tìm đồ vật hay mô tả khung cảnh phía trước?"
        elif item.target_obj and item.target_status not in {TargetStatus.MISSING, TargetStatus.AMBIGUOUS}:
            kind = "TARGET_CONFIRMATION_REQUIRED"
            message = (
                f"Bạn muốn Hina xử lý yêu cầu với {item.target_obj}, đúng không? "
                "Nếu không đúng, bạn hãy nói lại tên đồ vật."
            )
        else:
            kind = "TARGET_CLARIFICATION_REQUIRED"
            message = "Bạn muốn Hina xử lý yêu cầu với đồ vật nào? Bạn nói rõ tên đồ vật nhé."
        self.rounds += 1
        self.waiting, self.prompt_type = item, kind
        return DialogueAction(
            self,
            prompt={
                "type": kind,
                "request_id": self.request_id,
                "prompt_id": self.rounds,
                "message": message,
                "target_obj": item.target_obj,
            },
        )

    # Xác nhận chỉ thay trạng thái; không sửa điểm confidence mà API đã trả về.
    def _accept_candidate(self, status: TargetStatus) -> DialogueAction:
        candidate = self.waiting
        if candidate is None:
            raise ValueError("Không có đối tượng đang chờ xác nhận.")
        self.unresolved = [item for item in self.unresolved if intent_key(item) != intent_key(candidate)]
        self.accepted.append(candidate.model_copy(update={"target_status": status}))
        return self._next()

    # Phủ nhận mà chưa nêu tên mới luôn dẫn tới hỏi rõ đối tượng.
    def _reject_candidate(self) -> DialogueAction:
        candidate = self.waiting
        if candidate is None:
            raise ValueError("Không có đối tượng đang chờ xác nhận.")
        missing = candidate.model_copy(
            update={
                "target_obj": None,
                "target_confidence": None,
                "target_status": TargetStatus.MISSING,
            }
        )
        self.unresolved = [
            missing if intent_key(item) == intent_key(candidate) else item for item in self.unresolved
        ]
        return self._next()

    # Chỉ xử lý đồng ý hoặc phủ nhận rõ ràng; phản hồi khác phải phân tích lại bằng NLU.
    def confirm_response(self, text: str) -> DialogueAction | None:
        if self.prompt_type != "TARGET_CONFIRMATION_REQUIRED":
            return None
        confirmed = match_confirmation(text, _YES, _NO)
        if confirmed is True:
            return self._accept_candidate(TargetStatus.USER_CONFIRMED)
        if confirmed is False:
            return self._reject_candidate()
        return None

    # Chỉ tự chấp nhận mẫu yêu cầu thông thường đã biết; các nội dung khác cần xác nhận rõ.
    def _can_accept_implicitly(self) -> bool:
        item = self.waiting
        if item is None or normalize_words(item.target_obj or "") not in _ORDINARY_TARGETS:
            return False
        verb = {
            Intent.READ_TEXT: r"doc (?:chu |nhan |van ban )?(?:tren )?",
            Intent.OBJECT_QUERY: r"tim (?:giup toi )?",
        }.get(item.intent)
        if verb is None:
            return False
        target = re.escape(normalize_words(item.target_obj))
        pattern = rf"(?:(?:ban |hina )?hay |ban |hina )?{verb}{target}(?: giup toi| nhe| a)?"
        return all(re.fullmatch(pattern, normalize_words(text)) for text in (self.original, item.query))

    # Timeout phải khớp câu hỏi hiện tại; im lặng không phải xác nhận đối với nội dung quan trọng.
    def timeout(self, kind: str, prompt_id: int) -> DialogueAction:
        expected = (
            "CONFIRMATION_TIMEOUT"
            if self.prompt_type == "TARGET_CONFIRMATION_REQUIRED"
            else "CLARIFICATION_TIMEOUT"
        )
        if self.waiting is None or prompt_id != self.rounds or kind != expected:
            raise ValueError("Thông điệp quá hạn không khớp câu hỏi đang chờ.")
        if kind == "CONFIRMATION_TIMEOUT":
            if self._can_accept_implicitly():
                return self._accept_candidate(TargetStatus.IMPLICIT_ACCEPTED)
            return self._reject_candidate()
        return self._complete(failed=True)

    # Sau khi hết lượt hỏi, chỉ giữ phần có thể thực hiện độc lập và báo rõ phần bị bỏ.
    def _complete(self, failed: bool = False) -> DialogueAction:
        items = self.accepted
        rejected = list(self.rejected)
        if failed or rejected:
            items = [item for item in items if not _contains(item.query, _DEPENDENT)]
            rejected += [item.query for item in self.unresolved]
            rejected += [item.query for item in self.accepted if item not in items]
        if not items:
            if self.unresolved:
                intent_unclear = any(
                    item.intent_confidence < self._limits.nlu_min_confidence for item in self.unresolved
                )
                raise NluError(
                    "NLU_CLARIFICATION_FAILED" if intent_unclear else "TARGET_CLARIFICATION_FAILED"
                )
            raise NluError("UNSUPPORTED_INTENT")
        partial = None
        if rejected:
            partial = {
                "type": "NLU_PARTIAL_RESULT",
                "request_id": self.request_id,
                "accepted": [item.query for item in items],
                "unresolved": rejected,
                "message": "Hina sẽ thực hiện: "
                + "; ".join(item.query for item in items)
                + ". Chưa thể thực hiện: "
                + "; ".join(rejected)
                + ".",
            }
        self.waiting = None
        self.prompt_type = None
        return DialogueAction(
            self, result=NluResult(request_id=self.request_id, intents=items), partial=partial
        )
