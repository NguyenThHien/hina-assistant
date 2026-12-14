import json

from hina.shared.http import ApiInvalidResult, post_json


class ContentBlocked(Exception):
    pass


# Dùng chung giao thức chat có schema cho các khối, không trộn prompt nghiệp vụ.
async def chat_json(
    http,
    base_url,
    api_key,
    model,
    *,
    system,
    user,
    schema,
    timeout_s,
    max_tokens=700,
    max_response_bytes=8 * 1024 * 1024,
):
    options = {"reasoning_effort": "none"} if "deepseek" in model.casefold() else {}
    body = await post_json(
        http,
        base_url.rstrip("/") + "/v1/openai/chat/completions",
        headers={"Authorization": "Bearer " + api_key},
        timeout_s=timeout_s,
        max_response_bytes=max_response_bytes,
        payload={
            "model": model,
            "temperature": 0,
            "max_tokens": max_tokens,
            **options,
            "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}],
            "response_format": {
                "type": "json_schema",
                "json_schema": {"name": "hina_response", "strict": True, "schema": schema},
            },
        },
    )
    try:
        choice = body["choices"][0]
        message = choice["message"]
        if choice.get("finish_reason") == "content_filter" or message.get("refusal"):
            raise ContentBlocked("Nội dung không được dịch vụ hỗ trợ.")
        if choice["finish_reason"] != "stop" or not isinstance(message["content"], str):
            raise ValueError
        result = json.loads(message["content"])
        if not isinstance(result, dict):
            raise ValueError
        return result
    except (ValueError, KeyError, IndexError, TypeError, AttributeError):
        raise ApiInvalidResult("Nội dung phản hồi không đúng cấu trúc.") from None
