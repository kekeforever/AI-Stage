from __future__ import annotations

import os
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

from orch.bandit import Bandit
from orch.config import AppConfig
from orch.deepseek import complete_chat, parse_router_json
from orch.events import EventHub
from orch.models import Health, RunContext, Task, new_id
from orch.redact import redact
from orch.router import RouteDecision, route
from orch.store import Store, now_iso
from orch.workers.gui import GuiBridge, GuiRequest, HttpGuiBridge, health_for


class OrchestratorError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.message = message
        self.status = status


def build_prompt(task: Task, stage: str = "") -> str:
    parts: list[str] = []
    project = task.project.strip()
    if project:
        parts.append(f"项目目录（供参考；如果这个客户端能选工作区，就在这个目录里工作）：\n{project}")
    if stage.strip():
        parts.append(stage.strip())
    parts.append(f"任务：\n{task.prompt.strip()}")
    return "\n\n".join(parts)


class Orchestrator:
    def __init__(self, config: AppConfig, store: Store, bridge: GuiBridge | None = None):
        self.config = config
        self.store = store
        self.bridge = bridge or HttpGuiBridge(config)
        self.bandit = Bandit(store)
        self.hub = EventHub()
        self._router_key = ""
        self._cancel: dict[str, threading.Event] = {}
        self._recent_submits: list[tuple[float, str, str]] = []
        self._lock = threading.Lock()

    @classmethod
    def from_config(cls, config: AppConfig) -> Orchestrator:
        return cls(config, Store(config.support_dir / "history.sqlite"))

    def set_router_key(self, key: str) -> None:
        self._router_key = (key or "").strip()

    def router_key(self) -> str:
        if self._router_key:
            return self._router_key
        return (
            os.environ.get("AI_STAGE_DEEPSEEK_API_KEY", "").strip()
            or os.environ.get("DEEPSEEK_API_KEY", "").strip()
        )

    def submit(self, task: Task, background: bool = False) -> dict:
        fingerprint = "\n".join([task.prompt.strip(), task.project.strip(), task.strategy, task.agent or ""])
        now = time.monotonic()
        with self._lock:
            self._recent_submits = [item for item in self._recent_submits if now - item[0] <= 3]
            for _, key, task_id in reversed(self._recent_submits):
                if key != fingerprint:
                    continue
                try:
                    existing = self.store.task_view(task_id)
                except KeyError:
                    continue
                if existing["status"] in {"queued", "running"}:
                    return existing
        self.store.create_task(task)
        with self._lock:
            self._recent_submits.append((time.monotonic(), fingerprint, task.id))
            self._cancel[task.id] = threading.Event()
        if background:
            threading.Thread(target=self._execute, args=(task,), name=f"orch-{task.id}", daemon=True).start()
            return self.store.task_view(task.id)
        self._execute(task)
        return self.store.task_view(task.id)

    def decide_only(self, task: Task) -> dict:
        decision = self._route(task)
        view = {"id": task.id, "status": "decided", "prompt": task.prompt, "project": task.project, "runs": []}
        view.update(decision.to_dict())
        return view

    def cancel(self, task_id: str) -> dict:
        with self._lock:
            event = self._cancel.get(task_id)
        if event is not None:
            event.set()
        self.store.set_task_status(task_id, "cancelled", error="已取消")
        self.emit(task_id, "task_finished", "已取消")
        return self.store.task_view(task_id)

    def feedback(self, task_id: str, run_id: str, vote: str) -> dict:
        if vote not in {"up", "down"}:
            raise OrchestratorError("vote 只能是 up 或 down")
        run = self.store.run_row(run_id)
        if run is None or run["task_id"] != task_id:
            raise OrchestratorError("找不到这次运行", status=404)
        task = self.store.task_row(task_id)
        decision = {}
        if task and task.get("decision_json"):
            import json
            decision = json.loads(task["decision_json"])
        tags = (decision.get("tags") or {}).get("type") or "other"
        self.bandit.update(run["agent"], str(tags), vote == "up")
        usage = dict(run.get("usage") or {})
        usage["vote"] = vote
        self.store.update_run(run_id, usage=usage)
        self.emit(task_id, "feedback", "已记下" + ("好评" if vote == "up" else "差评"), run_id=run_id)
        return self.store.task_view(task_id)

    def test_router(self) -> dict:
        key = self.router_key()
        if not key:
            return {"ok": False, "error": "还没有填写 DeepSeek 密钥"}
        try:
            complete_chat(key, [{"role": "user", "content": "只回复 ok"}], timeout=15)
        except Exception as exc:
            return {"ok": False, "error": redact(str(exc))[:200]}
        return {"ok": True, "message": "已连上 DeepSeek"}

    def agents_view(self) -> list[dict]:
        statuses = self._statuses()
        bridge = statuses.get("_bridge") or {}
        view = []
        for client in self.config.clients:
            health = health_for(client, statuses if bridge else {client.id: {"allow_send": client.allow_send, "installed": True, "trusted": True}})
            if not bridge:
                health = Health(False, "AI Stage 的图形界面服务没开")
            cooled = self.store.cooldown_until(client.id) if hasattr(self.store, "cooldown_until") else 0
            status = _status_label(client, health, bridge, cooled)
            view.append(
                {
                    "name": client.id,
                    "id": client.id,
                    "display_name": client.display_name,
                    "bundle_id": client.bundle_id,
                    "app_path": client.app_path,
                    "available": health.ok and status == "就绪",
                    "reason": health.reason,
                    "status": status,
                    "allow_send": bool((statuses.get(client.id) or {}).get("allow_send", False)),
                    "enabled": client.enabled,
                    "disabled_reason": client.disabled_reason,
                    "profile": client.raw,
                }
            )
        return view

    def _statuses(self) -> dict:
        try:
            return self.bridge.statuses()
        except Exception:
            return {"_bridge": {"reachable": False, "kind": "error", "message": "图形界面服务没开"}}

    def _route(self, task: Task) -> RouteDecision:
        statuses = self._statuses()
        health = {client.id: health_for(client, statuses) for client in self.config.clients}
        return route(
            task,
            self.config.profiles,
            health,
            self.bandit,
            self.config.weights,
            api_key=self.router_key(),
            explore=self.config.explore,
            disabled_reasons={client.id: client.disabled_reason for client in self.config.clients},
        )

    def _execute(self, task: Task) -> None:
        try:
            decision = self._route(task)
            self.store.save_decision(task.id, decision.to_dict(), status="running")
            self.emit(task.id, "routed", decision.explanation)
            if not decision.chosen:
                self.store.set_task_status(task.id, "failed", error=decision.explanation or "没有可以派发的客户端")
                self.emit(task.id, "task_finished", decision.explanation or "失败")
                return
            if decision.strategy == "pipeline" and decision.roles:
                self._pipeline(task, decision)
            elif decision.strategy == "race" and len(decision.chosen) >= 2:
                self._race(task, decision)
            else:
                self._single(task, decision)
        except Exception as exc:
            self.store.set_task_status(task.id, "failed", error=redact(str(exc))[:300])
            self.emit(task.id, "task_finished", "失败")
        finally:
            with self._lock:
                self._cancel.pop(task.id, None)

    def _single(self, task: Task, decision: RouteDecision) -> None:
        agent = decision.chosen[0]
        output = self._one(task, agent, "single", build_prompt(task))
        status = "finished" if output == "ok" else ("cancelled" if output == "cancelled" else "failed")
        error = None if status == "finished" else _error_for(self.store, task.id)
        self.store.set_task_status(task.id, status, error=error, winner=self._run_id(task.id, agent) if status == "finished" else None)
        self.emit(task.id, "task_finished", "完成" if status == "finished" else (error or "失败"))

    def _race(self, task: Task, decision: RouteDecision) -> None:
        prompt = build_prompt(task)
        results: dict[str, str] = {}
        with ThreadPoolExecutor(max_workers=len(decision.chosen)) as pool:
            futures = {
                pool.submit(self._one, task, agent, "race", prompt): agent
                for agent in decision.chosen
            }
            for future in as_completed(futures):
                results[futures[future]] = future.result()
        if self._cancelled(task.id):
            self.store.set_task_status(task.id, "cancelled", error="已取消")
            self.emit(task.id, "task_finished", "已取消")
            return
        ok = [agent for agent, status in results.items() if status == "ok"]
        winner = self._judge(task, ok) if len(ok) >= 2 else (ok[0] if ok else None)
        status = "finished" if ok else "failed"
        self.store.set_task_status(
            task.id,
            status,
            error=None if ok else "没有客户端成功完成",
            winner=self._run_id(task.id, winner, "race") if winner else None,
        )
        self.emit(task.id, "task_finished", "完成" if ok else "失败")

    def _pipeline(self, task: Task, decision: RouteDecision) -> None:
        roles = decision.roles or {}
        plan_id = roles.get("plan") or decision.chosen[0]
        code_id = roles.get("code") or decision.chosen[0]
        review_id = roles.get("review") or decision.chosen[-1]
        plan_status = self._one(task, plan_id, "plan", build_prompt(task, "这一步只写方案，不要假装已经改完。"))
        if plan_status != "ok" or self._cancelled(task.id):
            self._close_partial(task, plan_status)
            return
        plan_text = self._summary(task.id, plan_id, "plan")
        code_status = self._one(
            task,
            code_id,
            "code",
            build_prompt(task, f"按下面的方案完成任务。\n\n方案：\n{plan_text}"),
        )
        if code_status != "ok" or self._cancelled(task.id):
            self._close_partial(task, code_status)
            return
        code_text = self._summary(task.id, code_id, "code")
        review_status = self._one(
            task,
            review_id,
            "review",
            build_prompt(task, f"审查下面的结果，指出问题。\n\n结果：\n{code_text}"),
        )
        status = "finished" if review_status == "ok" else ("cancelled" if review_status == "cancelled" else "failed")
        self.store.set_task_status(task.id, status, error=None if status == "finished" else _error_for(self.store, task.id))
        self.emit(task.id, "task_finished", "完成" if status == "finished" else "失败")

    def _close_partial(self, task: Task, status: str) -> None:
        if self._cancelled(task.id) or status == "cancelled":
            self.store.set_task_status(task.id, "cancelled", error="已取消")
            self.emit(task.id, "task_finished", "已取消")
            return
        self.store.set_task_status(task.id, "failed", error=_error_for(self.store, task.id) or "流水线中断")
        self.emit(task.id, "task_finished", "失败")

    def _one(self, task: Task, agent: str, role: str, prompt: str) -> str:
        if self._cancelled(task.id):
            return "cancelled"
        client = self.config.client(agent)
        run_id = self._run_id(task.id, agent, role)
        display = client.display_name if client else agent
        self.store.create_run(
            {
                "id": run_id,
                "task_id": task.id,
                "agent": agent,
                "display_name": display,
                "role": role,
                "status": "running",
                "progress": "正在打开新对话",
                "usage": {"bundle_id": client.bundle_id if client else ""},
                "started_at": now_iso(),
            }
        )
        self.emit(task.id, "run_started", f"{display} 开始", run_id=run_id)
        started = time.monotonic()
        request = GuiRequest(
            client_id=agent,
            prompt=prompt,
            project=task.project.strip(),
            timeout_s=task.timeout_s,
            run_id=run_id,
            profile=client.raw if client else {},
        )
        with self._lock:
            cancel = self._cancel.get(task.id) or threading.Event()
        ctx = RunContext(task=task, workdir=task.repo_path(), run_id=run_id, prompt=prompt, log_dir=self.config.support_dir / "logs")
        ctx.cancel = cancel
        try:
            output = self.bridge.run(request, cancel)
        except Exception as exc:
            output_status = "failed"
            self.store.update_run(run_id, status="failed", error=redact(str(exc))[:300], finished_at=now_iso())
            self.emit(task.id, "run_finished", f"{display} 出错", run_id=run_id)
            return output_status
        elapsed = int((time.monotonic() - started) * 1000)
        usage = {"bundle_id": client.bundle_id if client else "", "duration_ms": elapsed}
        self.store.update_run(
            run_id,
            status=output.status,
            progress="完成" if output.status == "ok" else (output.error or output.status),
            summary=output.summary,
            error=output.error,
            usage=usage,
            finished_at=now_iso(),
        )
        self.emit(task.id, "run_finished", f"{display}：{output.status}", run_id=run_id)
        return output.status

    def _judge(self, task: Task, agents: list[str]) -> str | None:
        if not agents:
            return None
        key = self.router_key()
        if not key or len(agents) < 2:
            return agents[0]
        replies = []
        for agent in agents:
            replies.append({"id": agent, "text": self._summary(task.id, agent)[:4000]})
        try:
            raw = complete_chat(
                key,
                [
                    {"role": "system", "content": "比较这些回复，只返回 JSON：{\"winner\":\"客户端 id\",\"reason\":\"一句中文\"}"},
                    {"role": "user", "content": f"任务：{task.prompt}\n回复：{replies}"},
                ],
                timeout=20,
            )
            parsed = parse_router_json(raw)
            winner = str(parsed.get("winner") or "")
            if winner in agents:
                tags = classify_type(task.prompt)
                self.bandit.update(winner, tags, True)
                for agent in agents:
                    if agent != winner:
                        self.bandit.update(agent, tags, False)
                self.emit(task.id, "judged", str(parsed.get("reason") or "已评出更好的回复"))
                return winner
        except Exception:
            return agents[0]
        return agents[0]

    def _summary(self, task_id: str, agent: str, role: str | None = None) -> str:
        for run in self.store.runs_for(task_id):
            if run["agent"] != agent:
                continue
            if role is not None and run.get("role") != role:
                continue
            if run.get("summary"):
                return str(run["summary"])
        return ""

    def _run_id(self, task_id: str, agent: str, role: str = "single") -> str:
        return f"run_{task_id}_{role}_{agent}"

    def _cancelled(self, task_id: str) -> bool:
        with self._lock:
            event = self._cancel.get(task_id)
        return bool(event and event.is_set())

    def emit(self, task_id: str, kind: str, message: str, run_id: str | None = None) -> None:
        event = self.store.add_event(task_id, kind, redact(message), run_id=run_id)
        self.hub.publish(task_id, event)


def classify_type(prompt: str) -> str:
    from orch.router import classify_rules

    return classify_rules(prompt).type


def _error_for(store: Store, task_id: str) -> str | None:
    for run in reversed(store.runs_for(task_id)):
        if run.get("error"):
            return str(run["error"])
    return None


def _status_label(client, health: Health, bridge: dict, cooled: float) -> str:
    if not client.enabled:
        return "已停用"
    if cooled and cooled > time.time():
        return "冷却"
    if not bridge or not bridge.get("reachable", False):
        return "未连接"
    reason = health.reason
    if reason == "未安装":
        return "未安装"
    if reason == "未授权":
        return "未授权"
    if reason == "还没允许发送":
        return "未允许"
    if reason == "运行中":
        return "运行中"
    if health.ok:
        return "就绪"
    return "未连接"
