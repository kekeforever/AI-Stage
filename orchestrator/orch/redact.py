from __future__ import annotations

import re

_SECRET = re.compile(
    r"(?i)(api[_-]?key|token|secret|authorization|password)([\"'\s:=]+)[^\s\"']+"
)
_QUERY = re.compile(r"(https?://[^\s?]+)\?[^\s]+")
_LONG_TOKEN = re.compile(r"\b(?:sk|rk|ghp|xox[baprs])-[A-Za-z0-9_\-]{8,}\b")


def redact(text: str) -> str:
    """Drop credential-shaped substrings before anything is stored or shown."""

    if not text:
        return ""
    cleaned = _QUERY.sub(r"\1?…", text)
    cleaned = _SECRET.sub(r"\1\2***", cleaned)
    cleaned = _LONG_TOKEN.sub("***", cleaned)
    return cleaned
