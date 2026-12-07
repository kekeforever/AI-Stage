from __future__ import annotations

import json
import re
from pathlib import Path
from typing import Any

from orch.models import WorkerOutput
from orch.process import ProcessResult
from orch.redact import redact

_AUTH = (
    "authentication required",
    "not logged",
    "not signed",
    "login required",
    "please log in",
    "sign in to",
    "missing_credential",
    "no api key",
    "未登录",
)
_QUOTA = (
    "rate limit",
    "quota",
    "too many requests",
    "usage limit",
    "insufficient_quota",
    "overloaded",
    "额度",
)


def classify_failure(text: str, exit_code: int | None, timed_out: bool = False, cancelled: bool = False, failed_event: bool = False) -> str:
    if cancelled:
        return "cancelled"
    if timed_out:
        return "timeout"
    low = text.lower()
    if any(hint in low for hint in _AUTH) or re.search(r"loggedin[\"']?\s*[:=]\s*false", low):
        return "auth"
    if any(hint in low for hint in _QUOTA):
        return "quota"
    if failed_event or exit_code not in (0, None):
        return "failed"
    return "ok"


def iter_json_events(text: str) -> list[dict[str, Any]]:
    stripped = text.strip()
    if not stripped:
        return []
    events: list[dict[str, Any]] = []
    parsed_line = False
    for line in text.splitlines():
        raw = line.strip()
        if not raw.startswith("{"):
            continue
        try:
            obj = json.loads(raw)
        except json.JSONDecodeError:
            continue
        parsed_line = True
        if isinstance(obj, dict):
            events.append(obj)
    if events:
        return events
    if not parsed_line and stripped.startswith("{"):
        try:
            obj = json.loads(stripped)
        except json.JSONDecodeError:
            return []
        if isinstance(obj, dict):
            return [obj]
        if isinstance(obj, list):
            return [item for item in obj if isinstance(item, dict)]
    return events


def event_type(event: dict[str, Any]) -> str:
    if isinstance(event.get("type"), str):
        return event["type"]
    message = event.get("msg")
    if isinstance(message, dict) and isinstance(message.get("type"), str):
        return message["type"]
    return ""


def event_text(event: dict[str, Any]) -> str:
    for key in ("text", "message", "result", "output", "content", "summary"):
        value = event.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
    error = event.get("error")
    if isinstance(error, str) and error.strip():
        return error.strip()
    if isinstance(error, dict):
        for key in ("message", "detail", "reason"):
            value = error.get(key)
            if isinstance(value, str) and value.strip():
                return value.strip()
    item = event.get("item")
    if isinstance(item, dict):
        nested = event_text(item)
        if nested:
            return nested
    message = event.get("msg")
    if isinstance(message, dict):
        return event_text(message)
    return ""


def failure_blob(events: list[dict[str, Any]], process: ProcessResult) -> str:
    parts = [process.stderr]
    for event in events:
        kind = event_type(event)
        failed = kind in {"turn.failed", "error", "final"} or event.get("is_error") is True or "error" in event
        if not failed:
            continue
        parts.append(event_text(event))
        error = event.get("error")
        if isinstance(error, dict):
            parts.append(json.dumps(error, ensure_ascii=False))
    return "\n".join(part for part in parts if part)


def extract_usage(events: list[dict[str, Any]]) -> dict[str, Any]:
    usage: dict[str, Any] = {}
    for event in events:
        raw = event.get("usage")
        if not isinstance(raw, dict):
            message = event.get("msg")
            if isinstance(message, dict) and isinstance(message.get("usage"), dict):
                raw = message["usage"]
        if not isinstance(raw, dict):
            continue
        for source, target in (
            ("input_tokens", "input_tokens"),
            ("output_tokens", "output_tokens"),
            ("input", "input_tokens"),
            ("output", "output_tokens"),
        ):
            if raw.get(source) is not None:
                usage[target] = raw[source]
    return usage


def last_agent_text(events: list[dict[str, Any]]) -> str:
    for event in reversed(events):
        kind = event_type(event)
        item = event.get("item") if isinstance(event.get("item"), dict) else None
        item_type = item.get("type") if item else ""
        if kind in {"agent_message", "result", "final"} or item_type in {"agent_message", "message"}:
            text = event_text(event)
            if text:
                return text
    for event in reversed(events):
        text = event_text(event)
        if text:
            return text
    return ""


def interpret_output(process: ProcessResult, events: list[dict[str, Any]], last_file: Path | None = None) -> WorkerOutput:
    file_text = ""
    if last_file is not None and last_file.is_file():
        file_text = last_file.read_text(encoding="utf-8", errors="replace").strip()
    summary = file_text or last_agent_text(events)
    kinds = {event_type(event) for event in events}
    failed_event = bool(kinds & {"turn.failed", "error"}) or any(event.get("is_error") is True for event in events)
    for event in events:
        if event_type(event) == "final" and event.get("ok") is False:
            failed_event = True
    status = classify_failure(
        failure_blob(events, process),
        process.exit_code,
        timed_out=process.timed_out,
        cancelled=process.cancelled,
        failed_event=failed_event,
    )
    if status == "ok" and "turn.completed" not in kinds and process.exit_code not in (0, None):
        status = "failed"
    usage = extract_usage(events)
    usage["duration_ms"] = process.duration_ms
    error = None if status == "ok" else (summary or process.stderr or status)[:500]
    return WorkerOutput(
        status=status,
        summary=redact(summary)[:8000],
        error=redact(error) if error else None,
        usage=usage,
        log=process.combined,
    )
