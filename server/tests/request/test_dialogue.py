import pytest

from hina.modules.intent.model import NluError, NluIntent, NluResult
from hina.modules.request.dialogue import NluDialogue


def item(**changes):
    values = dict(
        intent="READ_TEXT",
        intent_confidence=0.9,
        scope="OBJECT",
        target_obj="hộp sữa",
        target_confidence=0.9,
        target_status="IDENTIFIED",
        query="Đọc chữ trên hộp sữa",
    )
    return NluIntent(**(values | changes))


def result(*items):
    return NluResult(request_id=7, intents=list(items))


def test_clear_result_at_threshold_is_ready_without_prompt():
    state = NluDialogue(7, "đọc hộp sữa")
    action = state.apply(result(item(intent_confidence=0.8, target_confidence=0.8)))
    assert action.result.intents[0].target_obj == "hộp sữa"
    assert action.prompt is None


def test_two_unclear_rounds_then_fail_without_dispatch():
    state = NluDialogue(7, "làm giúp tôi")
    unclear = item(
        intent="UNKNOWN",
        intent_confidence=0.5,
        scope="NONE",
        target_obj=None,
        target_confidence=None,
        target_status="NO_TARGET",
    )
    first = state.apply(result(unclear))
    assert first.prompt["type"] == "INTENT_CLARIFICATION_REQUIRED"
    assert first.prompt["request_id"] == 7
    second = state.apply(result(unclear))
    assert second.prompt["prompt_id"] > first.prompt["prompt_id"]
    with pytest.raises(NluError) as error:
        state.apply(result(unclear))
    assert error.value.code == "NLU_CLARIFICATION_FAILED"


def test_explicit_confirmation_keeps_actual_score_and_marks_user_confirmation():
    state = NluDialogue(7, "đọc hộp sữa")
    action = state.apply(result(item(target_confidence=0.6, target_status="CANDIDATE")))
    assert action.prompt["type"] == "TARGET_CONFIRMATION_REQUIRED"
    confirmed = state.confirm_response("Đúng rồi")
    assert confirmed.result.intents[0].target_status == "USER_CONFIRMED"
    assert confirmed.result.intents[0].target_confidence == 0.6


def test_ordinary_confirmation_timeout_accepts_candidate():
    state = NluDialogue(7, "đọc hộp sữa")
    action = state.apply(result(item(target_confidence=0.7, target_status="CANDIDATE")))
    accepted = state.timeout("CONFIRMATION_TIMEOUT", action.prompt["prompt_id"])
    assert accepted.result.intents[0].target_status == "IMPLICIT_ACCEPTED"


def test_health_confirmation_timeout_never_accepts_candidate():
    state = NluDialogue(7, "đọc liều thuốc này")
    action = state.apply(
        result(
            item(
                query="Đọc liều thuốc",
                target_obj="lọ thuốc",
                target_confidence=0.6,
                target_status="CANDIDATE",
            )
        )
    )
    next_action = state.timeout("CONFIRMATION_TIMEOUT", action.prompt["prompt_id"])
    assert next_action.result is None
    assert next_action.prompt["type"] == "TARGET_CLARIFICATION_REQUIRED"


def test_partial_preserves_valid_entries_after_clarification_timeout():
    state = NluDialogue(7, "đọc hộp sữa và tìm cái kia")
    missing = item(
        intent="OBJECT_QUERY",
        target_obj=None,
        target_confidence=None,
        target_status="MISSING",
        query="Tìm cái kia",
    )
    action = state.apply(result(item(), missing))
    partial = state.timeout("CLARIFICATION_TIMEOUT", action.prompt["prompt_id"])
    assert len(partial.result.intents) == 1
    assert partial.result.intents[0].target_obj == "hộp sữa"
    assert partial.partial["type"] == "NLU_PARTIAL_RESULT"
    assert partial.partial["unresolved"] == ["Tìm cái kia"]


def test_stale_timeout_cannot_accept_target():
    state = NluDialogue(7, "đọc hộp sữa")
    action = state.apply(result(item(target_confidence=0.6, target_status="CANDIDATE")))
    with pytest.raises(ValueError):
        state.timeout("CONFIRMATION_TIMEOUT", action.prompt["prompt_id"] + 1)


def test_high_confidence_unknown_has_unsupported_error():
    state = NluDialogue(7, "không hỗ trợ")
    with pytest.raises(NluError) as error:
        state.apply(
            result(
                item(
                    intent="UNKNOWN",
                    intent_confidence=0.9,
                    scope="NONE",
                    target_obj=None,
                    target_confidence=None,
                    target_status="NO_TARGET",
                )
            )
        )
    assert error.value.code == "UNSUPPORTED_INTENT"


@pytest.mark.parametrize(
    "target,query",
    [
        ("paracetamol", "Đọc hộp paracetamol"),
        ("hộp sữa", "Đọc mã OTP trên hộp sữa"),
    ],
)
def test_implicit_confirmation_requires_positive_ordinary_request(target, query):
    state = NluDialogue(7, query)
    action = state.apply(
        result(item(query=query, target_obj=target, target_confidence=0.6, target_status="CANDIDATE"))
    )
    pending = state.timeout("CONFIRMATION_TIMEOUT", action.prompt["prompt_id"])
    assert pending.result is None
    assert pending.prompt["type"] == "TARGET_CLARIFICATION_REQUIRED"


def test_same_query_with_two_targets_preserves_both_tasks():
    state = NluDialogue(7, "Đọc hộp sữa và chai nước")
    action = state.apply(
        result(item(query="Đọc chữ", target_obj="hộp sữa"), item(query="Đọc chữ", target_obj="chai nước"))
    )
    assert [i.target_obj for i in action.result.intents] == ["hộp sữa", "chai nước"]


def test_rephrased_accepted_reading_is_not_repeated_during_clarification():
    state = NluDialogue(7, "Đọc chữ và tìm đồ vật kia")
    missing = item(
        intent="OBJECT_QUERY",
        query="Tìm đồ vật kia",
        target_obj=None,
        target_confidence=None,
        target_status="MISSING",
    )
    reading = item(
        scope="FULL_IMAGE",
        query="Đọc tất cả chữ",
        target_obj=None,
        target_confidence=None,
        target_status="NO_TARGET",
    )
    state.apply(result(reading, missing))
    action = state.apply(
        result(
            reading.model_copy(update={"query": "Đọc chữ trong ảnh"}),
            item(intent="OBJECT_QUERY", query="Tìm chai", target_obj="chai"),
        )
    )
    assert len(action.result.intents) == 2


def test_unsupported_prerequisite_cannot_dispatch_dependent_partial_task():
    state = NluDialogue(7, "Tìm tài liệu ngoài máy rồi đọc kết quả vừa tìm")
    unsupported = item(
        intent="UNKNOWN",
        scope="NONE",
        query="Tìm tài liệu ngoài máy",
        target_obj=None,
        target_confidence=None,
        target_status="NO_TARGET",
    )
    with pytest.raises(NluError):
        state.apply(result(unsupported, item(query="Đọc kết quả vừa tìm")))
