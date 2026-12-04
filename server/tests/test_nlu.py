import pytest

from hina.ai.base import Intent
from hina.ai.nlu.http import decode_prediction


# Kiểm tra hợp đồng JSON của API, không thay thế model hoặc gọi API giả.
def test_prediction_keeps_raw_scores_and_target():
    data = {
        "label": "ANSWER_VISUAL_QUESTION",
        "label_id": 3,
        "model_label": "ANSWER_VISUAL_QUESTION",
        "confidence": 0.994,
        "scores": {"ANSWER_VISUAL_QUESTION": 0.994},
        "target_obj": "cái chai",
        "truncated": False,
        "model_version": "v7.0+slots-v1.0",
    }
    result = decode_prediction(data)
    assert result.intent is Intent.ANSWER_VISUAL_QUESTION
    assert result.target_obj == "cái chai"
    assert result.details == data


def test_threshold_unknown_is_not_reported_as_network_error():
    result = decode_prediction(
        {"label": "UNKNOWN", "label_id": 5, "model_label": "READ_TEXT", "confidence": 0.7}
    )
    assert result.intent is Intent.UNKNOWN
    assert result.error is None


@pytest.mark.parametrize(
    "data",
    [
        None,
        [],
        {"label_id": True},
        {"label_id": 9},
        {"label_id": 1, "label": "END_SESSION"},
        {"label_id": 1, "label": "READ_TEXT", "confidence": float("nan")},
        {"label_id": 1, "label": "READ_TEXT", "confidence": 1.5},
        {"label_id": 1, "label": "READ_TEXT", "target_obj": []},
    ],
)
def test_invalid_prediction_is_rejected(data):
    with pytest.raises(ValueError):
        decode_prediction(data)


def test_truncated_prediction_does_not_execute_an_intent():
    result = decode_prediction({"label": "END_SESSION", "label_id": 4, "truncated": True})
    assert result.intent is Intent.UNKNOWN
    assert result.error == "nlu_truncated"
