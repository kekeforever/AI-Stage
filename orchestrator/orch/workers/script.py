from __future__ import annotations

import os
from pathlib import Path

from orch.config import AppConfig
from orch.models import AgentProfile, Health, RunContext, WorkerOutput
from orch.process import run_logged


class ScriptWorker:
    """Runs a local executable in the worktree. Useful for demos and for exercising race and pipeline."""

    kind = "cli"
    channel = "cli"

    def __init__(self, config: AppConfig, profile: AgentProfile):
        self.config = config
        self.profile = profile
        self.name = profile.name

    def health(self, force: bool = False) -> Health:
        del force
        path = self._script()
        if path is None:
            return Health(False, "没有配置演示脚本")
        if not path.is_file():
            return Health(False, "演示脚本不存在")
        if not os.access(path, os.X_OK):
            return Health(False, "演示脚本不可执行")
        return Health(True, "演示脚本")

    def run(self, ctx: RunContext) -> WorkerOutput:
        path = self._script()
        if path is None:
            return WorkerOutput(status="unavailable", error="没有配置演示脚本")
        ctx.emit(f"{self.profile.display_name} 开始执行")
        process = run_logged(
            [str(path)],
            cwd=ctx.workdir,
            timeout=ctx.task.timeout_s,
            cancel=ctx.cancel,
            tracker=ctx.tracker,
            env={
                "ORCH_PROMPT": ctx.prompt,
                "ORCH_AGENT": self.name,
                "ORCH_RUN_ID": ctx.run_id,
            },
            stdin_text=ctx.prompt,
        )
        summary = process.stdout.strip()
        if process.cancelled:
            status = "cancelled"
        elif process.timed_out:
            status = "timeout"
        elif process.exit_code == 0:
            status = "ok"
        else:
            status = "failed"
        error = None if status == "ok" else (process.stderr.strip() or summary or status)[:500]
        return WorkerOutput(
            status=status,
            summary=summary[:8000],
            error=error,
            usage={"duration_ms": process.duration_ms},
            log=process.combined,
        )

    def _script(self) -> Path | None:
        raw = (self.profile.script or "").strip()
        if not raw:
            return None
        return Path(raw).expanduser()
