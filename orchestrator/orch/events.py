from __future__ import annotations

import queue
import threading
from typing import Any


class EventHub:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._subs: dict[str, list[queue.Queue]] = {}

    def publish(self, task_id: str, event: dict[str, Any]) -> None:
        with self._lock:
            targets = list(self._subs.get(task_id, []))
        for item in targets:
            item.put(event)

    def subscribe(self, task_id: str) -> queue.Queue:
        item: queue.Queue = queue.Queue()
        with self._lock:
            self._subs.setdefault(task_id, []).append(item)
        return item

    def unsubscribe(self, task_id: str, item: queue.Queue) -> None:
        with self._lock:
            current = self._subs.get(task_id, [])
            self._subs[task_id] = [queued for queued in current if queued is not item]

    def close_all(self) -> None:
        with self._lock:
            groups = list(self._subs.values())
            self._subs.clear()
        for group in groups:
            for item in group:
                item.put(None)
