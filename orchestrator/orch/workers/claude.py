from __future__ import annotations

import re

from orch.binaries import resolve_binary
from orch.config import AppConfig
from orch.models import AgentProfile, Health, RunContext, WorkerOutput
from orch.process import ProcessResult, run_capture, run_logged
from orch.workers.base import HealthCache
from orch.workers.parsing import interpret_output, iter_json_events


def build_claude_argv(binary: str, prompt: str, workdir, model: str | None, permission_mode: str | None) -> list[str]:
    argv = [binary, "-p", prompt, "--output-format", "json", "--add-dir", str(workdir)]
    if model:
        argv.extend(["--model", model])
    if permission_mode:
        argv.extend(["--permission-mode", permission_mode])
    return argv


def interpret_claude_auth(result: ProcessResult) -> Health:
    text = f"{result.stdout}\n{result.stderr}"
    if result.timed_out:
        return Health(False, "登录检查超时")
    if re.search(r"loggedIn[\"']?\s*[:=]\s*true", text, re.IGNORECASE):
        return Health(True, "已登录")
    if re.search(r"loggedIn[\"']?\s*[:=]\s*false", text, re.IGNORECASE):
        return Health(False, "CLI 未登录")
    if result.exit_code == 0 and "logged" not in text.lower():
        return Health(True, "已安装")
    return Health(False, "CLI 未登录")


class ClaudeWorker:
    name = "claude"
    kind = "cli"
    channel = "cli"

    def __init__(self, config: AppConfig, profile: AgentProfile):
        self.config = config
        self.profile = profile
        self._cache = HealthCache()

    def health(self, force: bool = False) -> Health:
        return self._cache.get(force, self._probe)

    def _probe(self) -> Health:
        binary = resolve_binary(self.config.binaries.get("claude", []))
        if not binary:
            return Health(False, "未找到 claude，可在配置里改路径")
        result = run_capture([binary, "auth", "status"], timeout=15)
        return interpret_claude_auth(result)

    def run(self, ctx: RunContext) -> WorkerOutput:
        binary = resolve_binary(self.config.binaries.get("claude", []))
        if not binary:
            return WorkerOutput(status="unavailable", error="未找到 claude")
        argv = build_claude_argv(
            binary,
            ctx.prompt,
            ctx.workdir,
            self.profile.model,
            self.profile.permission_mode,
        )
        ctx.emit("Claude Code 开始执行")
        process = run_logged(
            argv,
            cwd=ctx.workdir,
            timeout=ctx.task.timeout_s,
            cancel=ctx.cancel,
            tracker=ctx.tracker,
        )
        return interpret_output(process, iter_json_events(process.stdout))
