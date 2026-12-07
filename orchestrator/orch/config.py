from __future__ import annotations

import os
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import yaml

from orch.models import AgentProfile, Weights

BUNDLED_CONFIG = Path(__file__).resolve().parents[1] / "config" / "agents.yaml"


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


@dataclass
class AppConfig:
    support_dir: Path
    profiles: list[AgentProfile]
    weights: Weights
    binaries: dict[str, list[str]]
    server_host: str = "127.0.0.1"
    server_port: int = 8765
    gui_host: str = "127.0.0.1"
    gui_port: int = 8766
    timeout_s: float = 600
    test_timeout_s: float = 300
    quota_cooldown_s: float = 900
    explore: bool = True
    classifier_mode: str = "rules"
    deepseek_key_env: str = "DEEPSEEK_API_KEY"
    source: Path | None = None

    def profile(self, name: str) -> AgentProfile | None:
        for item in self.profiles:
            if item.name == name:
                return item
        return None


def _float(value: Any, default: float) -> float:
    try:
        return float(value)
    except (TypeError, ValueError):
        return default


def _profile(name: str, raw: dict[str, Any]) -> AgentProfile:
    skills = {str(key): _float(val, 0.5) for key, val in (raw.get("skills") or {}).items()}
    return AgentProfile(
        name=name,
        display_name=str(raw.get("display_name") or name),
        kind=str(raw.get("kind") or "cli"),
        channel=str(raw.get("channel") or raw.get("kind") or "cli"),
        cost=_float(raw.get("cost"), 0.5),
        speed=min(1.0, max(0.0, _float(raw.get("speed"), 0.5))),
        supports_vision=bool(raw.get("supports_vision")),
        skills=skills,
        implemented=bool(raw.get("implemented", True)),
        model=(str(raw["model"]) if raw.get("model") else None),
        sandbox=(str(raw["sandbox"]) if raw.get("sandbox") else None),
        approval_policy=(str(raw["approval_policy"]) if raw.get("approval_policy") else None),
        ephemeral=bool(raw.get("ephemeral")),
        permission_mode=(str(raw["permission_mode"]) if raw.get("permission_mode") else None),
        mode=(str(raw["mode"]) if raw.get("mode") else None),
        cli_profile=(str(raw["profile"]) if raw.get("profile") else None),
        script=(str(raw["script"]).strip() if raw.get("script") else None) or None,
    )


def config_from_mapping(data: dict[str, Any], source: Path | None = None, home: Path | None = None) -> AppConfig:
    server = data.get("server") or {}
    gui = data.get("gui") or {}
    defaults = data.get("defaults") or {}
    scoring = data.get("scoring") or {}
    binaries = {
        str(key): [str(item) for item in value]
        for key, value in (data.get("binaries") or {}).items()
        if isinstance(value, list)
    }
    profiles = [
        _profile(str(name), raw if isinstance(raw, dict) else {})
        for name, raw in (data.get("agents") or {}).items()
    ]
    for raw in data.get("mocks") or []:
        if not isinstance(raw, dict) or not str(raw.get("name") or "").strip():
            continue
        script = str(raw.get("script") or "").strip()
        if not script:
            continue
        profile = _profile(str(raw["name"]).strip(), raw)
        profile.script = script
        profile.kind = "cli"
        profile.channel = "cli"
        profiles.append(profile)
    weights = Weights(
        cost=_float(scoring.get("cost_weight"), 0.15),
        latency=_float(scoring.get("latency_weight"), 0.15),
        queue=_float(scoring.get("queue_weight"), 0.25),
        gui_penalty=_float(scoring.get("gui_penalty"), 0.05),
        cost_sensitive_multiplier=_float(scoring.get("cost_sensitive_multiplier"), 2.5),
    )
    return AppConfig(
        support_dir=home or support_dir(),
        profiles=profiles,
        weights=weights,
        binaries=binaries,
        server_host=str(server.get("host") or "127.0.0.1"),
        server_port=int(server.get("port") or 8765),
        gui_host=str(gui.get("bridge_host") or "127.0.0.1"),
        gui_port=int(gui.get("bridge_port") or 8766),
        timeout_s=_float(defaults.get("timeout_s"), 600),
        test_timeout_s=_float(defaults.get("test_timeout_s"), 300),
        quota_cooldown_s=_float(defaults.get("quota_cooldown_s"), 900),
        explore=bool(defaults.get("explore", True)),
        classifier_mode=str(defaults.get("classifier") or "rules"),
        deepseek_key_env=str(defaults.get("deepseek_key_env") or "DEEPSEEK_API_KEY"),
        source=source,
    )


def load_config(path: Path | None = None, support: Path | None = None) -> AppConfig:
    file = path or discover_config_path()
    data: dict[str, Any] = {}
    if file is not None and file.is_file():
        loaded = yaml.safe_load(file.read_text(encoding="utf-8")) or {}
        if not isinstance(loaded, dict):
            raise ValueError(f"配置文件必须是映射：{file}")
        data = loaded
    return config_from_mapping(data, source=file, home=support)
