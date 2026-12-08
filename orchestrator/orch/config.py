from __future__ import annotations

import json
import os
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import yaml

from orch.models import AgentProfile, Weights

BUNDLED_CONFIG = Path(__file__).resolve().parents[1] / "config" / "agents.yaml"
BUNDLED_CLIENTS = Path(__file__).resolve().parents[1] / "config" / "clients.json"


def support_dir() -> Path:
    override = os.environ.get("AI_STAGE_SUPPORT_DIR")
    if override:
        return Path(override).expanduser()
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "AIStage"
    xdg = os.environ.get("XDG_DATA_HOME")
    base = Path(xdg) if xdg else Path.home() / ".local" / "share"
    return base / "ai-stage"


def discover_config_path() -> Path | None:
    env = os.environ.get("AI_STAGE_ORCH_CONFIG")
    if env:
        return Path(env).expanduser()
    user = support_dir() / "orchestrator.yaml"
    if user.is_file():
        return user
    if BUNDLED_CONFIG.is_file():
        return BUNDLED_CONFIG
    return None


def clients_path() -> Path:
    env = os.environ.get("AI_STAGE_CLIENTS_FILE")
    if env:
        return Path(env).expanduser()
    user = support_dir() / "clients.json"
    if user.is_file():
        return user
    return BUNDLED_CLIENTS


@dataclass
class ClientProfile:
    id: str
    display_name: str
    bundle_id: str
    app_path: str
    enabled: bool
    allow_send: bool
    supports_workspace: bool
    disabled_reason: str
    cost: float
    speed: float
    supports_vision: bool
    skills: dict[str, float]
    raw: dict[str, Any] = field(repr=False)

    def as_agent(self) -> AgentProfile:
        return AgentProfile(
            name=self.id,
            display_name=self.display_name,
            kind="gui",
            channel="gui",
            cost=self.cost,
            speed=self.speed,
            supports_vision=self.supports_vision,
            skills=dict(self.skills),
            implemented=self.enabled,
        )


@dataclass
class AppConfig:
    support_dir: Path
    profiles: list[AgentProfile]
    clients: list[ClientProfile]
    weights: Weights
    server_host: str = "127.0.0.1"
    server_port: int = 8765
    gui_host: str = "127.0.0.1"
    gui_port: int = 8766
    timeout_s: float = 600
    quota_cooldown_s: float = 900
    explore: bool = True
    source: Path | None = None

    def profile(self, name: str) -> AgentProfile | None:
        for item in self.profiles:
            if item.name == name:
                return item
        return None

    def client(self, name: str) -> ClientProfile | None:
        for item in self.clients:
            if item.id == name:
                return item
        return None


def _float(value: Any, default: float) -> float:
    try:
        return float(value)
    except (TypeError, ValueError):
        return default


def load_clients(path: Path | None = None) -> list[ClientProfile]:
    file = path or clients_path()
    data = json.loads(file.read_text(encoding="utf-8"))
    clients: list[ClientProfile] = []
    for raw in data.get("clients") or []:
        if not isinstance(raw, dict) or not str(raw.get("id") or "").strip():
            continue
        skills = {str(key): _float(val, 0.5) for key, val in (raw.get("skills") or {}).items()}
        clients.append(
            ClientProfile(
                id=str(raw["id"]).strip(),
                display_name=str(raw.get("display_name") or raw["id"]),
                bundle_id=str(raw.get("bundle_id") or ""),
                app_path=str(raw.get("app_path") or ""),
                enabled=bool(raw.get("enabled", True)),
                allow_send=bool(raw.get("allow_send", False)),
                supports_workspace=bool(raw.get("supports_workspace", False)),
                disabled_reason=str(raw.get("disabled_reason") or ""),
                cost=_float(raw.get("cost"), 0.5),
                speed=min(1.0, max(0.0, _float(raw.get("speed"), 0.5))),
                supports_vision=bool(raw.get("supports_vision")),
                skills=skills or {"default": 0.5},
                raw=raw,
            )
        )
    return clients


def config_from_mapping(
    data: dict[str, Any],
    source: Path | None = None,
    clients: list[ClientProfile] | None = None,
) -> AppConfig:
    server = data.get("server") or {}
    gui = data.get("gui") or {}
    defaults = data.get("defaults") or {}
    scoring = data.get("scoring") or {}
    loaded = list(clients) if clients is not None else load_clients()
    weights = Weights(
        cost=_float(scoring.get("cost_weight"), 0.15),
        latency=_float(scoring.get("latency_weight"), 0.15),
        queue=_float(scoring.get("queue_weight"), 0.25),
        gui_penalty=0.0,
        cost_sensitive_multiplier=_float(scoring.get("cost_sensitive_multiplier"), 2.5),
    )
    return AppConfig(
        support_dir=support_dir(),
        profiles=[item.as_agent() for item in loaded],
        clients=loaded,
        weights=weights,
        server_host=str(server.get("host") or "127.0.0.1"),
        server_port=int(server.get("port") or 8765),
        gui_host=str(gui.get("bridge_host") or "127.0.0.1"),
        gui_port=int(gui.get("bridge_port") or 8766),
        timeout_s=_float(defaults.get("timeout_s"), 600),
        quota_cooldown_s=_float(defaults.get("quota_cooldown_s"), 900),
        explore=bool(defaults.get("explore", True)),
        source=source,
    )


def load_config(path: Path | None = None, support: Path | None = None) -> AppConfig:
    chosen = path or discover_config_path()
    data: dict[str, Any] = {}
    if chosen is not None and chosen.is_file():
        loaded = yaml.safe_load(chosen.read_text(encoding="utf-8")) or {}
        if isinstance(loaded, dict):
            data = loaded
    config = config_from_mapping(data, source=chosen)
    if support is not None:
        config.support_dir = support
    return config
