from __future__ import annotations

import json
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

from orch.config import AppConfig
from orch.models import AgentProfile, Health, RunContext, WorkerOutput
from orch.safety import workspace_allows
from orch.workers.base import HealthCache


def gui_config_path(config: AppConfig) -> Path:
    return config.support_dir / "orchestrator-gui.json"


def read_gui_file(path: Path) -> dict:
    if not path.is_file():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {}
    return data if isinstance(data, dict) else {}


def _request(url: str, payload: dict | None, timeout: float) -> tuple[int, dict]:
    data = None if payload is None else json.dumps(payload).encode("utf-8")
    headers = {"Content-Type": "application/json"} if payload is not None else {}
    request = urllib.request.Request(url, data=data, headers=headers, method="POST" if payload is not None else "GET")
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read().decode("utf-8", errors="replace")
            body = json.loads(raw) if raw else {}
            return response.status, body if isinstance(body, dict) else {"raw": body}
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode("utf-8", errors="replace")
        try:
            parsed = json.loads(raw)
        except json.JSONDecodeError:
            parsed = {"error": raw[:300]}
        if not isinstance(parsed, dict):
            parsed = {"error": str(parsed)}
        return exc.code, parsed
    except Exception as exc:
        return 0, {"error": str(exc)}


class AntigravityGuiWorker:
    """Asks AI Stage to paste into the configured Antigravity workspace. One job at a time lives in the app."""

    name = "antigravity-gui"
    kind = "gui"
    channel = "gui"

    def __init__(self, config: AppConfig, profile: AgentProfile):
        self.config = config
        self.profile = profile
        self._cache = HealthCache(ttl=5)

    def health(self, force: bool = False) -> Health:
        return self._cache.get(force, self._probe)

    def _probe(self) -> Health:
        root, reason = self._configured_root()
        if root is None:
            return Health(False, reason)
        code, _body = _request(self._url("/health"), None, timeout=0.4)
        if code != 200:
            return Health(False, "AI Stage 的图形界面服务没开")
        return Health(True, "可发到已配置的工作区")

    def run(self, ctx: RunContext) -> WorkerOutput:
        root, reason = self._configured_root()
        if root is None:
            return WorkerOutput(status="unavailable", error=reason)
        if not workspace_allows(root, str(ctx.workdir)):
            return WorkerOutput(
                status="unavailable",
                error="隔离目录不在已配置的图形工作区里面。请把工作区设成仓库目录。",
            )
        prompt = (
            "你正在为编排器工作。请只修改这个目录里的文件，不要改目录以外的内容：\n"
            f"{ctx.workdir}\n\n任务：\n{ctx.prompt}"
        )
        job_id = f"job_{ctx.run_id}"
        code, body = _request(
            self._url("/gui/jobs"),
            {
                "id": job_id,
                "agent": "antigravity",
                "workspace": str(ctx.workdir),
                "prompt": prompt,
                "dry_run": False,
                "timeout_s": ctx.task.timeout_s,
            },
            timeout=5,
        )
        if code == 0:
            return WorkerOutput(status="failed", error=body.get("error") or "连不上 AI Stage")
        if code in {403, 409}:
            return WorkerOutput(status="unavailable", error=str(body.get("error") or "图形界面未启用"))
        if code >= 400:
            return WorkerOutput(status="failed", error=str(body.get("error") or "图形任务被拒绝"))
        ctx.emit("已交给 AI Stage，等待 Antigravity")
        deadline = time.time() + ctx.task.timeout_s + 20
        while time.time() < deadline:
            if ctx.cancel.is_set():
                _request(self._url(f"/gui/jobs/{job_id}/cancel"), {}, timeout=2)
                return WorkerOutput(status="cancelled", error="已取消")
            status_code, snap = _request(self._url(f"/gui/jobs/{job_id}"), None, timeout=3)
            if status_code == 0:
                time.sleep(1)
                continue
            state = str(snap.get("state") or "")
            if snap.get("progress"):
                ctx.emit(str(snap["progress"])[:180])
            if state in {"finished", "failed", "disabled", "timeout", "cancelled"}:
                mapped = {
                    "finished": "ok",
                    "failed": "failed",
                    "disabled": "unavailable",
                    "timeout": "timeout",
                    "cancelled": "cancelled",
                }[state]
                return WorkerOutput(
                    status=mapped,
                    summary=str(snap.get("summary") or ""),
                    error=None if mapped == "ok" else str(snap.get("error") or snap.get("summary") or state),
                    log=json.dumps(snap, ensure_ascii=False),
                )
            time.sleep(1)
        return WorkerOutput(status="timeout", error="等待图形界面结果超时")

    def _configured_root(self) -> tuple[str | None, str]:
        data = read_gui_file(gui_config_path(self.config))
        if not data.get("enabled"):
            return None, "图形界面发送还没打开。在 AI Stage 的任务面板里填写工作区并允许发送。"
        target = ((data.get("targets") or {}).get("antigravity") or {})
        workspace = str(target.get("workspace") or "").strip()
        if not workspace:
            return None, "还没配置 Antigravity 的目标工作区"
        if not Path(workspace).expanduser().is_dir():
            return None, "Antigravity 目标工作区不存在"
        return workspace, ""

    def _url(self, path: str) -> str:
        return f"http://{self.config.gui_host}:{self.config.gui_port}{path}"


class MiniMaxGuiWorker:
    """Placeholder. The Swift side can already locate the input; sending is the next adapter."""

    name = "minimax-gui"
    kind = "gui"
    channel = "gui"

    def __init__(self, config: AppConfig, profile: AgentProfile):
        self.config = config
        self.profile = profile

    def health(self, force: bool = False) -> Health:
        del force
        return Health(False, "MiniMax 只能走图形界面，发送留到下一版")

    def run(self, ctx: RunContext) -> WorkerOutput:
        del ctx
        return WorkerOutput(status="unavailable", error="MiniMax 的图形发送还没做")


def gui_dry_run(config: AppConfig, agent: str, timeout: float = 45) -> dict:
    """Ask the running AI Stage app to locate an input. Nothing is pasted or sent."""

    if agent not in {"antigravity", "minimax"}:
        return {"state": "failed", "error": "试运行只支持 antigravity 或 minimax", "progress": ""}
    job_id = f"dry_{uuid.uuid4().hex[:12]}"
    base = f"http://{config.gui_host}:{config.gui_port}"
    code, body = _request(
        f"{base}/gui/jobs",
        {
            "id": job_id,
            "agent": agent,
            "workspace": "",
            "prompt": "",
            "dry_run": True,
            "timeout_s": 30,
        },
        timeout=5,
    )
    if code == 0:
        # 连不上时 urllib 的原文是英文的 <urlopen error ...>，换成能看懂的说明。
        detail = str(body.get("error") or "")
        message = "AI Stage 的图形界面服务没开（127.0.0.1:%d 连不上）。请先启动带调度功能的新版 AI Stage。" % config.gui_port
        if detail and "Connection refused" not in detail:
            message += f"（{detail}）"
        return {"state": "failed", "error": message, "progress": ""}
    if code >= 400:
        return {"state": "failed", "error": str(body.get("error") or "试运行被拒绝"), "progress": ""}
    deadline = time.time() + timeout
    while time.time() < deadline:
        status, snap = _request(f"{base}/gui/jobs/{job_id}", None, timeout=3)
        if status == 0:
            time.sleep(0.4)
            continue
        state = str(snap.get("state") or "")
        if state in {"finished", "failed", "disabled", "timeout", "cancelled"}:
            return snap
        time.sleep(0.4)
    return {"state": "timeout", "error": "试运行超时", "progress": "试运行超时"}
