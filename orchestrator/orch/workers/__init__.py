from __future__ import annotations

from orch.config import AppConfig
from orch.models import AgentProfile
from orch.workers.antigravity import AntigravityWorker
from orch.workers.claude import ClaudeWorker
from orch.workers.codex import CodexWorker
from orch.workers.deepseek import DeepSeekWorker
from orch.workers.gui import AntigravityGuiWorker, MiniMaxGuiWorker
from orch.workers.script import ScriptWorker

_FACTORIES = {
    "codex": CodexWorker,
    "claude": ClaudeWorker,
    "antigravity": AntigravityWorker,
    "deepseek": DeepSeekWorker,
    "antigravity-gui": AntigravityGuiWorker,
    "minimax-gui": MiniMaxGuiWorker,
}


def build_workers(config: AppConfig) -> list:
    workers = []
    for profile in config.profiles:
        if profile.script:
            workers.append(ScriptWorker(config, profile))
            continue
        factory = _FACTORIES.get(profile.name)
        if factory is None:
            continue
        workers.append(factory(config, profile))
    return workers


def profile_or_blank(config: AppConfig, name: str) -> AgentProfile:
    found = config.profile(name)
    if found is not None:
        return found
    return AgentProfile(
        name=name,
        display_name=name,
        kind="cli",
        channel="cli",
        cost=0.5,
        speed=0.5,
        supports_vision=False,
        skills={"default": 0.5},
    )
