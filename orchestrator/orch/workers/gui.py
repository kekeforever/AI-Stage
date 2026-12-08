from __future__ import annotations

import errno
import json
import time
import urllib.error
import urllib.request
import uuid
from dataclasses import dataclass

from orch.config import AppConfig, ClientProfile
from orch.models import Health, WorkerOutput


def classify_transport(exc: BaseException) -> str:
    """Split a dead bridge from a timeout or a transient bad response."""

    if isinstance(exc, TimeoutError):
        return "timeout"
    if isinstance(exc, urllib.error.URLError):
        reason = exc.reason
        if isinstance(reason, TimeoutError):
            return "timeout"
        number = getattr(reason, "errno", None)
        text = str(reason).lower()
        if number in {errno.ECONNREFUSED, 61, 111} or "connection refused" in text or "errno 61" in text or "errno 111" in text:
            return "refused"
        if "timed out" in text or "timeout" in text:
            return "timeout"
    return "error"


def probe_health(url: str, timeout: float = 1.5, retries: int = 2) -> tuple[str, str]:
    """GET a health URL. Connection refused returns immediately. Timeout and HTTP 400 are retried."""

    attempts = 1 + max(0, retries)
    last = "error"
    for index in range(attempts):
        try:
            with urllib.request.urlopen(url, timeout=timeout) as response:
                if response.status == 200:
                    return "ok", "图形界面服务在应答"
                last = "transient" if response.status == 400 else "error"
        except urllib.error.HTTPError as exc:
            last = "transient" if exc.code == 400 else "error"
        except Exception as exc:
            kind = classify_transport(exc)
            if kind == "refused":
                return "refused", "AI Stage 的图形界面服务没开"
            last = "timeout" if kind == "timeout" else "error"
        if index + 1 < attempts and last in {"transient", "timeout", "error"}:
            time.sleep(0.05)
    if last == "transient":
        return "transient", "图形界面服务暂时返回了无效响应，已重试仍然失败"
    if last == "timeout":
        return "timeout", "图形界面服务应答超时，已重试仍然失败"
    return "error", "图形界面服务没有正常应答"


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
        kind = classify_transport(exc)
        if kind == "refused":
            return 0, {"error": "AI Stage 的图形界面服务没开", "kind": "refused"}
        if kind == "timeout":
            return 0, {"error": "图形界面服务应答超时", "kind": "timeout"}
        return 0, {"error": str(exc), "kind": kind}


@dataclass
class GuiRequest:
    client_id: str
    prompt: str
    project: str
    timeout_s: float
    run_id: str
    profile: dict
    dry_run: bool = False


class GuiBridge:
    def statuses(self) -> dict[str, dict]:
        return {}

    def run(self, request: GuiRequest, cancel) -> WorkerOutput:
        raise NotImplementedError


class HttpGuiBridge(GuiBridge):
    def __init__(self, config: AppConfig):
        self.config = config

    def statuses(self) -> dict[str, dict]:
        kind, message = probe_health(self._url("/health"))
        if kind != "ok":
            return {"_bridge": {"reachable": False, "kind": kind, "message": message}}
        code, body = _request(self._url("/gui/clients"), None, timeout=1.5)
        if code != 200:
            return {"_bridge": {"reachable": True, "kind": "error", "message": "读不到客户端状态"}}
        found: dict[str, dict] = {"_bridge": {"reachable": True, "kind": "ok", "message": message}}
        for item in body.get("clients") or []:
            if isinstance(item, dict) and item.get("id"):
                found[str(item["id"])] = item
        return found

    def run(self, request: GuiRequest, cancel) -> WorkerOutput:
        code, body = _request(
            self._url("/gui/jobs"),
            {
                "id": request.run_id,
                "agent": request.client_id,
                "workspace": request.project,
                "prompt": request.prompt,
                "dry_run": request.dry_run,
                "timeout_s": request.timeout_s,
                "profile": request.profile,
            },
            timeout=5,
        )
        if code == 0:
            kind = str(body.get("kind") or "")
            if kind == "refused":
                return WorkerOutput(status="unavailable", error="AI Stage 的图形界面服务没开")
            return WorkerOutput(status="failed", error=str(body.get("error") or "连不上 AI Stage"))
        if code in {403, 409}:
            return WorkerOutput(status="unavailable", error=str(body.get("error") or "还没允许发送"))
        if code >= 400:
            return WorkerOutput(status="failed", error=str(body.get("error") or "图形任务被拒绝"))
        deadline = time.time() + request.timeout_s + 20
        while time.time() < deadline:
            if cancel.is_set():
                _request(self._url(f"/gui/jobs/{request.run_id}/cancel"), {}, timeout=2)
                return WorkerOutput(status="cancelled", error="已取消")
            status_code, snap = _request(self._url(f"/gui/jobs/{request.run_id}"), None, timeout=3)
            if status_code == 0:
                time.sleep(0.4)
                continue
            state = str(snap.get("state") or "")
            if state in {"finished", "failed", "disabled", "timeout", "cancelled"}:
                mapped = {
                    "finished": "ok",
                    "failed": "failed",
                    "disabled": "unavailable",
                    "timeout": "timeout",
                    "cancelled": "cancelled",
                }[state]
                summary = str(snap.get("summary") or "")
                error = None if mapped == "ok" else str(snap.get("error") or summary or state)
                return WorkerOutput(status=mapped, summary=summary, error=error, log=json.dumps(snap, ensure_ascii=False))
            time.sleep(0.6)
        return WorkerOutput(status="timeout", error="等待图形界面结果超时")

    def _url(self, path: str) -> str:
        return f"http://{self.config.gui_host}:{self.config.gui_port}{path}"


def health_for(client: ClientProfile, statuses: dict[str, dict]) -> Health:
    bridge = statuses.get("_bridge") or {}
    if bridge and not bridge.get("reachable", True):
        kind = str(bridge.get("kind") or "")
        if kind == "refused":
            return Health(False, "AI Stage 的图形界面服务没开")
        if kind == "timeout":
            return Health(False, "图形界面服务应答超时，已重试仍然失败")
        if kind == "transient":
            return Health(False, "图形界面服务暂时返回了无效响应，已重试仍然失败")
        return Health(False, str(bridge.get("message") or "图形界面服务没开"))
    info = statuses.get(client.id) or {}
    if info:
        if not info.get("installed", True):
            return Health(False, "未安装")
        if info.get("trusted") is False:
            return Health(False, "未授权")
        if not info.get("allow_send", False):
            return Health(False, "还没允许发送")
        if info.get("running"):
            return Health(True, "运行中")
        return Health(True, "就绪")
    if not client.enabled:
        return Health(False, client.disabled_reason or "已停用")
    return Health(False, "还没允许发送" if not client.allow_send else "未连接")


def gui_dry_run(config: AppConfig, agent: str, timeout: float = 45) -> dict:
    known = {item.id for item in config.clients}
    if agent not in known:
        return {"state": "failed", "error": "没有这个客户端", "progress": ""}
    kind, message = probe_health(f"http://{config.gui_host}:{config.gui_port}/health")
    if kind == "refused":
        return {"state": "failed", "error": message, "progress": ""}
    if kind != "ok":
        return {"state": "failed", "error": message, "progress": ""}
    client = config.client(agent)
    job_id = f"dry_{uuid.uuid4().hex[:12]}"
    code, body = _request(
        f"http://{config.gui_host}:{config.gui_port}/gui/jobs",
        {
            "id": job_id,
            "agent": agent,
            "workspace": "",
            "prompt": "",
            "dry_run": True,
            "timeout_s": 30,
            "profile": client.raw if client else {},
        },
        timeout=5,
    )
    if code == 0:
        detail = str(body.get("error") or "")
        if body.get("kind") == "refused" or "Connection refused" in detail:
            return {"state": "failed", "error": "AI Stage 的图形界面服务没开", "progress": ""}
        return {"state": "failed", "error": detail or "连不上 AI Stage", "progress": ""}
    if code >= 400:
        return {"state": "failed", "error": str(body.get("error") or "试运行被拒绝"), "progress": ""}
    deadline = time.time() + timeout
    while time.time() < deadline:
        status, snap = _request(f"http://{config.gui_host}:{config.gui_port}/gui/jobs/{job_id}", None, timeout=3)
        if status == 0:
            time.sleep(0.4)
            continue
        state = str(snap.get("state") or "")
        if state in {"finished", "failed", "disabled", "timeout", "cancelled"}:
            return snap
        time.sleep(0.4)
    return {"state": "timeout", "error": "试运行超时", "progress": "试运行超时"}
