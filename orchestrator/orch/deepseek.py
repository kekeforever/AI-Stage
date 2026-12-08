from __future__ import annotations

import json
import urllib.error
import urllib.request

from orch.redact import redact

API_URL = "https://api.deepseek.com/chat/completions"
MODEL = "deepseek-chat"

ROUTER_SYSTEM = (
    "你是 AI Stage 的调度员。只能从用户给出的客户端里选。"
    "回复必须是一个 JSON 对象，不要写其它文字，不要用 markdown。"
    "字段：clients（客户端 id 数组；单个任务 1 个，赛马 2 到 3 个），"
    "strategy（single 或 race），reason（一句中文，说明为什么交给他们，不要写分数或概率）。"
)


class DeepSeekError(RuntimeError):
    pass


def build_request(api_key: str, messages: list[dict[str, str]], timeout: float = 20) -> urllib.request.Request:
    payload = {"model": MODEL, "messages": messages, "temperature": 0}
    return urllib.request.Request(
        API_URL,
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        },
        method="POST",
    )


def complete_chat(api_key: str, messages: list[dict[str, str]], timeout: float = 20) -> str:
    """Call DeepSeek chat completions. The key is never included in the raised error."""

    request = build_request(api_key, messages, timeout=timeout)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as exc:
        detail = redact(exc.read().decode("utf-8", errors="replace")[:300])
        raise DeepSeekError(f"DeepSeek 返回 {exc.code}：{detail}") from None
    except Exception as exc:
        raise DeepSeekError(f"连不上 DeepSeek：{redact(str(exc))[:200]}") from None
    try:
        data = json.loads(raw)
        return str(data["choices"][0]["message"]["content"])
    except (KeyError, IndexError, TypeError, json.JSONDecodeError) as exc:
        raise DeepSeekError("DeepSeek 的响应里没有回复正文") from exc


def parse_router_json(text: str) -> dict:
    cleaned = text.strip()
    if cleaned.startswith("```"):
        cleaned = cleaned.split("\n", 1)[-1]
        if cleaned.endswith("```"):
            cleaned = cleaned[: cleaned.rfind("```")]
    start = cleaned.find("{")
    end = cleaned.rfind("}")
    if start < 0 or end <= start:
        raise DeepSeekError("DeepSeek 没有返回 JSON")
    data = json.loads(cleaned[start : end + 1])
    if not isinstance(data, dict):
        raise DeepSeekError("DeepSeek 没有返回 JSON 对象")
    return data
