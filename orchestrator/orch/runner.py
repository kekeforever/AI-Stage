from __future__ import annotations

import tempfile
import threading
import time
from pathlib import Path

from orch.bandit import Bandit
from orch.classifier import HybridClassifier, LLMClassifier, RulesClassifier
from orch.config import AppConfig
from orch.events import EventHub
from orch.judge import judge
from orch.models import Health, RunContext, Task, TaskTags, new_id
from orch.process import ProcessTracker, run_logged
from orch.redact import redact
from orch.router import RouteDecision, format_local, route
from orch.store import Store, now_iso
from orch.workers import build_workers
from orch.worktree import Worktree, WorktreeError, WorktreeManager

_ADOPTABLE_ROLES = {"single", "race", "code"}
_RETRYABLE = {"timeout", "failed"}


class OrchestratorError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.message = message
        self.status = status


class Orchestrator:
    def __init__(self, config: AppConfig, store: Store, workers: list, classifier: HybridClassifier | None = None):
        self.config = config
        self.store = store
        self.workers = {worker.name: worker for worker in workers}
        self.classifier = classifier or HybridClassifier(RulesClassifier())
        self.bandit = Bandit(store)
        self.worktrees = WorktreeManager()
        self.hub = EventHub()
        self._lock = threading.Lock()
        self._active: dict[str, int] = {}
        self._events: dict[str, list[threading.Event]] = {}
        self._trackers: dict[str, list[ProcessTracker]] = {}
        self._cancel_requested: set[str] = set()

    @classmethod
    def from_config(cls, config: AppConfig) -> Orchestrator:
        config.support_dir.mkdir(parents=True, exist_ok=True)
        workers = build_workers(config)
        classifier = HybridClassifier(RulesClassifier())
        if config.classifier_mode == "llm":
            classifier = HybridClassifier(RulesClassifier(), LLMClassifier(lambda prompt: _complete_cheap(workers, prompt)))
        store = Store(config.support_dir / "orchestrator.sqlite")
        return cls(config, store, workers, classifier)

    def submit(self, task: Task, background: bool = True) -> dict:
        self._prepare(task)
        self.store.create_task(task)
        if background:
            threading.Thread(target=self._execute_safe, args=(task,), daemon=True).start()
            return self.store.task_view(task.id)
        self._execute_safe(task)
        return self.store.task_view(task.id)

    def decide_only(self, task: Task) -> dict:
        self._prepare(task)
        self.store.create_task(task)
        decision = self._route(task)
        self.store.save_decision(task.id, decision.to_dict(), status="decided")
        self.emit(task.id, "routing", decision.explanation)
        return self.store.task_view(task.id)

    def cancel(self, task_id: str) -> dict:
        if self.store.task_row(task_id) is None:
            raise OrchestratorError("找不到这个任务", 404)
        with self._lock:
            self._cancel_requested.add(task_id)
            events = list(self._events.get(task_id, []))
            trackers = list(self._trackers.get(task_id, []))
        for event in events:
            event.set()
        for tracker in trackers:
            tracker.kill_all()
        self.emit(task_id, "progress", "正在取消")
        return self.store.task_view(task_id)

    def adopt(self, task_id: str, run_id: str) -> dict:
        try:
            view = self.store.task_view(task_id)
        except KeyError as exc:
            raise OrchestratorError("找不到这个任务", 404) from exc
        run = self.store.run_row(run_id)
        if run is None or run["task_id"] != task_id:
            raise OrchestratorError("找不到这次运行", 404)
        if not run.get("worktree") or not run.get("branch") or not run.get("base_sha"):
            raise OrchestratorError("这次运行没有可合并的隔离目录")
        if view.get("adopted_run_id"):
            raise OrchestratorError("这个任务已经采纳过了，不能重复采纳")
        worktree = Worktree(Path(run["worktree"]), run["branch"], run["base_sha"], run["agent"])
        outcome = self.worktrees.adopt(Path(view["repo"]), worktree)
        if not outcome.ok:
            raise OrchestratorError(outcome.message)
        tags = TaskTags.from_dict(view.get("tags"))
        self.bandit.update(run["agent"], tags.type, True)
        self.store.mark_adopted(task_id, run_id)
        self._discard_task_worktrees(Path(view["repo"]), task_id)
        self.emit(task_id, "adopted", f"已采纳 {run.get('display_name') or run['agent']}")
        return self.store.task_view(task_id)

    def agents_view(self) -> list[dict]:
        now = time.time()
        rows = []
        for profile in self.config.profiles:
            worker = self.workers.get(profile.name)
            if worker is None:
                state = Health(False, "没有适配器")
            else:
                state = worker.health(force=False)
            until = self.store.cooldown_until(profile.name)
            cooling = until > now
            reason = state.reason
            if cooling:
                when = f"额度冷却中，到 {format_local(until)}"
                reason = when if state.ok else f"{state.reason}；{when}"
            rows.append(
                {
                    "name": profile.name,
                    "display_name": profile.display_name,
                    "kind": profile.kind,
                    "channel": profile.channel,
                    "available": bool(state.ok and profile.implemented and not cooling),
                    "reason": reason,
                    "cooldown_until": format_local(until) if cooling else None,
                }
            )
        return rows

    def gc(self, repo: Path | None = None, apply: bool = False) -> dict:
        """Preview or delete worktrees this history positively knows are disposable.

        Anything on disk that this support directory does not record is kept and reported.
        `apply` is false by default so a plain `orch gc` cannot delete a race that is
        still waiting to be adopted in another history database.
        """

        repos: set[Path] = set()
        if repo is not None:
            repos.add(repo.expanduser().resolve())
        disposable: list[tuple[Path, Worktree]] = []
        known_paths: set[tuple[str, str]] = set()
        known_branches: set[tuple[str, str]] = set()
        for run in self.store.all_runs():
            task = self.store.task_row(run["task_id"])
            run_repo = Path(task["repo"]).resolve() if task and task.get("repo") else None
            path = run.get("worktree")
            branch = run.get("branch")
            if run_repo is None or not path or not branch:
                continue
            repos.add(run_repo)
            resolved = str(Path(path).resolve())
            known_paths.add((str(run_repo), resolved))
            known_branches.add((str(run_repo), branch))
            if _keep_for_adoption(task, run):
                continue
            disposable.append(
                (
                    run_repo,
                    Worktree(Path(path), branch, run.get("base_sha") or "", run.get("agent") or ""),
                )
            )

        would_remove = [str(item.path) for _repo, item in disposable]
        would_remove.extend(item.branch for _repo, item in disposable)
        kept_unknown: list[str] = []
        for item in repos:
            worktrees, branches = self.worktrees.list_managed(item)
            repo_key = str(item)
            for path, branch in worktrees:
                if (repo_key, str(path)) not in known_paths:
                    kept_unknown.append(str(path))
                    if branch and (repo_key, branch) not in known_branches:
                        kept_unknown.append(branch)
            for branch in branches:
                if (repo_key, branch) not in known_branches:
                    kept_unknown.append(branch)

        removed: list[str] = []
        if apply:
            for run_repo, worktree in disposable:
                self.worktrees.remove(run_repo, worktree)
                removed.append(str(worktree.path))
                removed.append(worktree.branch)
        return {
            "dry_run": not apply,
            "would_remove": _unique(would_remove),
            "removed": _unique(removed),
            "kept_unknown": _unique(kept_unknown),
        }

    def emit(self, task_id: str, kind: str, message: str, run_id: str | None = None) -> None:
        event = self.store.add_event(task_id, kind, message, run_id=run_id)
        self.hub.publish(task_id, event)

    def _prepare(self, task: Task) -> None:
        if task.strategy not in {"auto", "single", "race", "pipeline"}:
            raise OrchestratorError("策略只能是 auto、single、race 或 pipeline")
        if task.mode not in {"auto", "cli", "gui"}:
            raise OrchestratorError("模式只能是 auto、cli 或 gui")
        if not task.prompt.strip():
            raise OrchestratorError("任务内容是空的")
        repo = task.repo_path()
        task.repo = str(repo)
        if task.timeout_s <= 0:
            task.timeout_s = self.config.timeout_s

    def _execute_safe(self, task: Task) -> None:
        try:
            self._execute(task)
        except Exception as exc:
            self.store.set_task_status(task.id, "failed", error=f"内部错误：{exc}")
            self.emit(task.id, "task_finished", f"内部错误：{exc}")

    def _execute(self, task: Task) -> None:
        self.store.set_task_status(task.id, "running")
        decision = self._route(task)
        self.store.save_decision(task.id, decision.to_dict(), status="running")
        self.emit(task.id, "routing", decision.explanation)
        if not decision.chosen:
            self.store.set_task_status(task.id, "failed", error="没有可用的智能体")
            self.emit(task.id, "task_finished", "没有可用的智能体")
            return
        if decision.strategy == "race":
            self._race(task, decision)
        elif decision.strategy == "pipeline":
            self._pipeline(task, decision)
        else:
            self._single(task, decision)

    def _single(self, task: Task, decision: RouteDecision) -> None:
        for agent in decision.chosen + decision.fallback:
            if self._cancelled(task.id):
                self._close(task, cancelled=True)
                return
            status = self._attempt(task, decision, agent, role="single", prompt=task.prompt, retry=True)
            if status == "ok":
                self._close(task)
                return
            if status == "cancelled":
                self._close(task, cancelled=True)
                return
        self._close(task)

    def _race(self, task: Task, decision: RouteDecision) -> None:
        statuses: dict[str, str] = {}

        def body(agent: str) -> None:
            statuses[agent] = self._attempt(task, decision, agent, role="race", prompt=task.prompt, retry=False)

        threads = [threading.Thread(target=body, args=(agent,), daemon=True) for agent in decision.chosen]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        if self._cancelled(task.id):
            self._close(task, cancelled=True)
            return
        if any(status == "ok" for status in statuses.values()):
            self._close(task)
            return
        for agent in decision.fallback:
            if self._cancelled(task.id):
                break
            if self._attempt(task, decision, agent, role="single", prompt=task.prompt, retry=True) == "ok":
                break
        self._close(task)

    def _pipeline(self, task: Task, decision: RouteDecision) -> None:
        roles = decision.roles or {}
        planner = roles.get("plan")
        coder = roles.get("code")
        reviewer = roles.get("review")
        plan_summary = ""
        if planner:
            status = self._attempt(
                task,
                decision,
                planner,
                role="plan",
                prompt="只写实现方案，不要修改文件。\n\n" + task.prompt,
                retry=False,
            )
            if self._cancelled(task.id):
                self._close(task, cancelled=True)
                return
            if status == "ok":
                plan_summary = self._latest_summary(task.id, "plan")
            else:
                self.emit(task.id, "progress", "方案阶段没有完成，实现阶段改用原始任务")
        if self._cancelled(task.id):
            self._close(task, cancelled=True)
            return
        code_prompt = task.prompt
        if plan_summary:
            code_prompt += "\n\n实现方案：\n" + plan_summary[:8000]
        code_status = "failed"
        if coder:
            code_status = self._attempt(task, decision, coder, role="code", prompt=code_prompt, retry=True)
        if code_status != "ok":
            for agent in decision.fallback:
                if self._cancelled(task.id):
                    break
                code_status = self._attempt(task, decision, agent, role="code", prompt=code_prompt, retry=True)
                if code_status == "ok":
                    break
        if code_status == "ok" and reviewer and not self._cancelled(task.id):
            diff = self._latest_diff(task.id, "code")
            self._attempt(
                task,
                decision,
                reviewer,
                role="review",
                prompt="审查下面的 diff，只给简短意见，不要改文件。\n\n" + diff[:8000],
                retry=False,
            )
        self._close(task)

    def _attempt(
        self,
        task: Task,
        decision: RouteDecision,
        agent: str,
        role: str,
        prompt: str,
        retry: bool,
    ) -> str:
        profile = self.config.profile(agent)
        worker = self.workers.get(agent)
        display = profile.display_name if profile else agent
        if worker is None:
            self.emit(task.id, "progress", f"{display} 没有适配器")
            return "unavailable"
        state = worker.health(force=True)
        if not state.ok:
            self.emit(task.id, "progress", f"{display} 不可用：{state.reason}")
            return "unavailable"
        try:
            slot = role if role in {"plan", "code", "review"} else None
            worktree = self.worktrees.create(task.repo_path(), task.id, agent, task.base_ref, slot=slot)
        except WorktreeError as exc:
            self.emit(task.id, "progress", exc.message)
            return "failed"
        run_id = new_id("run")
        self.store.create_run(
            {
                "id": run_id,
                "task_id": task.id,
                "agent": agent,
                "display_name": display,
                "role": role,
                "status": "running",
                "progress": "正在运行",
                "worktree": str(worktree.path),
                "branch": worktree.branch,
                "base_sha": worktree.base_sha,
                "route_score": decision.score_of(agent),
                "adoptable": role in _ADOPTABLE_ROLES,
                "started_at": now_iso(),
            }
        )
        self.emit(task.id, "run_started", f"{display} 开始", run_id=run_id)
        ctx = self._context(task, worktree.path, run_id, prompt)
        self._register(task.id, ctx)
        self._inc(agent)
        try:
            output = worker.run(ctx)
            if output.status in _RETRYABLE and retry and not ctx.cancel.is_set():
                self.store.update_run(run_id, progress="失败后重试一次")
                self.emit(task.id, "progress", f"{display} 失败，重试一次", run_id=run_id)
                output = worker.run(ctx)
            if output.status == "quota":
                self.store.set_cooldown(agent, time.time() + self.config.quota_cooldown_s, "quota")
            if (ctx.cancel.is_set() or self._cancelled(task.id)) and output.status != "ok":
                output.status = "cancelled"
                output.error = output.error or "已取消"
            collected = self.worktrees.collect(worktree)
            tests = (
                self._run_tests(task, worktree.path)
                if output.status in {"ok", "failed"}
                else {"ran": False, "passed": None, "exit_code": None, "output": ""}
            )
            if tests.get("ran"):
                self.bandit.update(agent, decision.tags.type, bool(tests.get("passed")))
            log_path = self._write_log(ctx, output.log)
            adoptable = _run_is_adoptable(role, output.status, collected.files)
            self.store.update_run(
                run_id,
                status=output.status,
                progress=_progress_label(output.status),
                summary=output.summary,
                error=output.error,
                diff_stats=collected.as_stats(),
                diff_preview=collected.preview[:12000],
                tests=tests,
                usage=output.usage,
                log_path=str(log_path),
                finished_at=now_iso(),
                adoptable=adoptable,
            )
            if not adoptable:
                self._discard_worktree(task.repo_path(), worktree, run_id)
            self.emit(task.id, "run_finished", f"{display}：{_progress_label(output.status)}", run_id=run_id)
            return output.status
        except Exception as exc:
            self.store.update_run(
                run_id,
                status="failed",
                progress="失败",
                error=str(exc),
                finished_at=now_iso(),
                adoptable=False,
            )
            self._discard_worktree(task.repo_path(), worktree, run_id)
            self.emit(task.id, "run_finished", f"{display} 出错：{exc}", run_id=run_id)
            return "failed"
        finally:
            self._dec(agent)

    def _close(self, task: Task, cancelled: bool = False) -> None:
        if cancelled or self._cancelled(task.id):
            self._discard_task_worktrees(task.repo_path(), task.id)
            self.store.set_task_status(task.id, "cancelled", error="已取消")
            self.emit(task.id, "task_finished", "已取消")
            return
        runs = self.store.runs_for(task.id)
        winner = judge([run for run in runs if run.get("adoptable")]) or judge(runs)
        status, error = _task_outcome(runs)
        self.store.set_task_status(task.id, status, error=error, winner=winner)
        self.emit(task.id, "task_finished", "完成" if status == "finished" else (error or "失败"))

    def _discard_worktree(self, repo: Path, worktree: Worktree, run_id: str) -> None:
        try:
            self.worktrees.remove(repo, worktree)
        except Exception:
            return
        self.store.update_run(run_id, adoptable=False)

    def _discard_task_worktrees(self, repo: Path, task_id: str) -> None:
        for run in self.store.runs_for(task_id):
            path = run.get("worktree")
            branch = run.get("branch")
            if not path or not branch:
                continue
            self._discard_worktree(
                repo,
                Worktree(Path(path), branch, run.get("base_sha") or "", run.get("agent") or ""),
                run["id"],
            )

    def _run_tests(self, task: Task, workdir: Path) -> dict:
        if not task.test_cmd:
            return {"ran": False, "passed": None, "exit_code": None, "output": ""}
        self.emit(task.id, "progress", "正在跑测试")
        result = run_logged(["bash", "-lc", task.test_cmd], cwd=workdir, timeout=self.config.test_timeout_s)
        passed = result.exit_code == 0 and not result.timed_out and not result.cancelled
        return {
            "ran": True,
            "passed": passed,
            "exit_code": result.exit_code,
            "output": redact(result.combined)[:8000],
        }

    def _route(self, task: Task) -> RouteDecision:
        health = {name: worker.health(force=True) for name, worker in self.workers.items()}
        tags = self.classifier.classify(task)
        return route(
            task,
            self.config.profiles,
            health,
            self.bandit,
            tags,
            self.config.weights,
            self._queue_depth,
            self.store.cooldown_until,
            time.time(),
            self.config.explore,
        )

    def _context(self, task: Task, workdir: Path, run_id: str, prompt: str) -> RunContext:
        log_dir = self.config.support_dir / "logs" / task.id / run_id
        log_dir.mkdir(parents=True, exist_ok=True)
        cancel = threading.Event()
        tracker = ProcessTracker()
        ctx = RunContext(
            task=task,
            workdir=workdir,
            run_id=run_id,
            prompt=prompt,
            log_dir=log_dir,
            cancel=cancel,
            tracker=tracker,
            emit=lambda message: self.emit(task.id, "progress", message, run_id=run_id),
        )
        return ctx

    def _register(self, task_id: str, ctx: RunContext) -> None:
        with self._lock:
            self._events.setdefault(task_id, []).append(ctx.cancel)
            if ctx.tracker is not None:
                self._trackers.setdefault(task_id, []).append(ctx.tracker)

    def _cancelled(self, task_id: str) -> bool:
        with self._lock:
            if task_id in self._cancel_requested:
                return True
            events = self._events.get(task_id, [])
        return any(event.is_set() for event in events)

    def _inc(self, agent: str) -> None:
        with self._lock:
            self._active[agent] = self._active.get(agent, 0) + 1

    def _dec(self, agent: str) -> None:
        with self._lock:
            self._active[agent] = max(0, self._active.get(agent, 1) - 1)

    def _queue_depth(self, profile) -> float:
        with self._lock:
            if profile.channel == "gui":
                return float(
                    sum(self._active.get(item.name, 0) for item in self.config.profiles if item.channel == "gui")
                )
            return float(self._active.get(profile.name, 0))

    def _latest_summary(self, task_id: str, role: str) -> str:
        for run in reversed(self.store.runs_for(task_id)):
            if run["role"] == role:
                return run.get("summary") or ""
        return ""

    def _latest_diff(self, task_id: str, role: str) -> str:
        for run in reversed(self.store.runs_for(task_id)):
            if run["role"] == role:
                return run.get("diff_preview") or ""
        return ""

    @staticmethod
    def _write_log(ctx: RunContext, text: str) -> Path:
        path = ctx.log_dir / "agent.log"
        path.write_text(text or "", encoding="utf-8")
        return path


def _run_is_adoptable(role: str, status: str, files: int) -> bool:
    """Keep a worktree only when the user might still adopt that diff."""

    if role not in _ADOPTABLE_ROLES or status == "cancelled":
        return False
    if status == "ok":
        return True
    return status in {"failed", "timeout"} and files > 0


def _has_diff(run: dict) -> bool:
    stats = run.get("diff_stats") or {}
    return any(int(stats.get(key) or 0) > 0 for key in ("files", "insertions", "deletions"))


def _task_outcome(runs: list[dict]) -> tuple[str, str | None]:
    """A green process with failed tests and an empty diff is not a finished task."""

    any_diff = any(_has_diff(run) for run in runs)
    tested = [run.get("tests") or {} for run in runs if (run.get("tests") or {}).get("ran")]
    if tested and not any(item.get("passed") for item in tested) and not any_diff:
        return "failed", "测试没有通过，也没有产生代码改动"
    if any(run.get("status") == "ok" for run in runs):
        return "finished", None
    return "failed", "没有智能体成功完成"


def _keep_for_adoption(task: dict | None, run: dict) -> bool:
    if task is None:
        return False
    if task["status"] in {"queued", "running"}:
        return True
    if task.get("adopted_run_id") or task["status"] == "cancelled":
        return False
    return bool(run.get("adoptable"))


def _unique(items: list[str]) -> list[str]:
    seen: list[str] = []
    for item in items:
        if item and item not in seen:
            seen.append(item)
    return seen


def _progress_label(status: str) -> str:
    return {
        "ok": "完成",
        "failed": "失败",
        "timeout": "超时",
        "quota": "额度不足",
        "auth": "需要登录",
        "unavailable": "不可用",
        "cancelled": "已取消",
    }.get(status, status)


def _complete_cheap(workers: list, prompt: str) -> str | None:
    """One short call on the cheapest healthy CLI worker. Failure just keeps the rule tags."""

    cli = [worker for worker in workers if getattr(worker, "channel", "") == "cli"]
    healthy = []
    for worker in cli:
        try:
            state = worker.health(force=False)
        except Exception:
            continue
        if state.ok:
            healthy.append(worker)
    if not healthy:
        return None
    worker = min(healthy, key=lambda item: getattr(getattr(item, "profile", None), "cost", 1))
    try:
        with tempfile.TemporaryDirectory(prefix="orch-classify-") as directory:
            root = Path(directory)
            run_logged(["git", "init", "-q", "-b", "main"], cwd=root, timeout=10)
            task = Task(prompt=prompt, repo=str(root), timeout_s=45, strategy="single", mode="cli")
            ctx = RunContext(task=task, workdir=root, run_id="classify", prompt=prompt, log_dir=root / "log")
            output = worker.run(ctx)
    except Exception:
        return None
    if output.status != "ok":
        return None
    return output.summary or None
