from __future__ import annotations

import time

from orch.models import Health


class HealthCache:
    def __init__(self, ttl: float = 30) -> None:
        self.ttl = ttl
        self._value: Health | None = None
        self._at = 0.0

    def get(self, force: bool, compute):
        now = time.time()
        if not force and self._value is not None and now - self._at < self.ttl:
            return self._value
        value = compute()
        self._value = value
        self._at = now
        return value
