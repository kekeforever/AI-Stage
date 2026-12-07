from __future__ import annotations

from orch.binaries import resolve_binary
from orch.config import AppConfig
from orch.models import AgentProfile, Health, RunContext, WorkerOutput
from orch.process import ProcessResult, run_capture, run_logged
from orch.workers.base import HealthCache
from orch.workers.parsing import interpret_output, iter_json_events


def build_agy_argv(binary: str, prompt: str, model: str | None, mode: str | None) -> list[str]:
    argv = [binary, "-p", prompt, "--output-format", "json", "--mode", mode or "auto"]
    if model:
        argv.extend(["--model", model])
    return argv


def interpret_agy_auth(result: ProcessResult) -> Health:
    text = f"{result.stdout}\n{result.stderr}".lower()
    if result.timed_out:
        return Health(False, "登录检查超时")
    if any(hint in text for hint in ("authentication required", "not logged", "sign in", "oauth", "login required")):
        return Health(False, "CLI 未登录")
    if result.exit_code == 0:
        return Health(True, "已登录")
    return Health(False, "CLI 未登录")


class AntigravityWorker:
    name = "antigravity"
    kind = "cli"
    channel = "cli"

    def __init__(self, config: AppConfig, profile: AgentProfile):
        self.config = config
        self.profile = profile
        self._cache = HealthCache()

    def health(self, force: bool = False) -> Health:
        return self._cache.get(force, self._probe)

    def _probe(self) -> Health:
        binary = resolve_binary(self.config.binaries.get("agy", []))
        if not binary:
            return Health(False, "未找到 agy，可在配置里改路径")
        result = run_capture([binary, "models"], timeout=12)
        return interpret_agy_auth(result)

    def run(self, ctx: RunContext) -> WorkerOutput:
        binary = resolve_binary(self.config.binaries.get("agy", []))
        if not binary:
            return WorkerOutput(status="unavailable", error="未找到 agy")
        argv = build_agy_argv(binary, ctx.prompt, self.profile.model, self.profile.mode)
        ctx.emit("Antigravity 开始执行")
        process = run_logged(
            argv,
            cwd=ctx.workdir,
            timeout=ctx.task.timeout_s,
            cancel=ctx.cancel,
            tracker=ctx.tracker,
        )
        return interpret_output(process, iter_json_events(process.stdout))
