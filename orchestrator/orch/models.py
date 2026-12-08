from __future__ import annotations

import threading
import uuid
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable


def new_id(prefix: str) -> str:
    return f"{prefix}_{uuid.uuid4().hex[:12]}"


@dataclass
class Task:
    prompt: str
    project: str = ""
    id: str = field(default_factory=lambda: new_id("task"))
    timeout_s: float = 600
    strategy: str = "auto"
    agent: str | None = None
    base_ref: str = ""
    test_cmd: str | None = None
    mode: str = "gui"
    attachments: list[str] = field(default_factory=list)

    @property
    def repo(self) -> str:
        return self.project

    def repo_path(self) -> Path:
        text = self.project.strip()
        return Path(text).expanduser() if text else Path()


@dataclass
class TaskTags:
    type: str = "other"
    difficulty: str = "medium"
    language: str = "unknown"
    needs_vision: bool = False
    cost_sensitive: bool = False

    def to_dict(self) -> dict[str, Any]:
        return {
            "type": self.type,
            "difficulty": self.difficulty,
            "language": self.language,
            "needs_vision": self.needs_vision,
            "cost_sensitive": self.cost_sensitive,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any] | None) -> TaskTags:
        data = data or {}
        return cls(
            type=str(data.get("type") or "other"),
            difficulty=str(data.get("difficulty") or "medium"),
            language=str(data.get("language") or "unknown"),
            needs_vision=bool(data.get("needs_vision")),
            cost_sensitive=bool(data.get("cost_sensitive")),
        )


@dataclass
class Health:
    ok: bool
    reason: str


@dataclass
class WorkerOutput:
    status: str
    summary: str = ""
    error: str | None = None
    usage: dict[str, Any] = field(default_factory=dict)
    log: str = ""


@dataclass
class RunContext:
    task: Task
    workdir: Path
    run_id: str
    prompt: str
    log_dir: Path
    cancel: threading.Event = field(default_factory=threading.Event)
    tracker: Any = None
    emit: Callable[[str], None] = field(default=lambda _message: None)

    def track(self, proc: Any) -> None:
        if self.tracker is not None:
            self.tracker.add(proc)


@dataclass
class AgentProfile:
    name: str
    display_name: str
    kind: str
    channel: str
    cost: float
    speed: float
    supports_vision: bool
    skills: dict[str, float]
    implemented: bool = True
    model: str | None = None
    sandbox: str | None = None
    approval_policy: str | None = None
    ephemeral: bool = False
    permission_mode: str | None = None
    mode: str | None = None
    cli_profile: str | None = None
    script: str | None = None

    def skill_for(self, tags: TaskTags) -> float:
        base = float(self.skills.get(tags.type, self.skills.get("default", 0.5)))
        if tags.needs_vision:
            if not self.supports_vision:
                base *= 0.15
            else:
                base = max(base, float(self.skills.get("vision", base)))
        return base


@dataclass
class Weights:
    cost: float = 0.15
    latency: float = 0.15
    queue: float = 0.25
    gui_penalty: float = 0.05
    cost_sensitive_multiplier: float = 2.5
