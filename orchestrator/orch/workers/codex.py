from __future__ import annotations

from pathlib import Path

from orch.binaries import resolve_binary
from orch.config import AppConfig
from orch.models import AgentProfile, Health, RunContext, WorkerOutput
from orch.process import ProcessResult, run_capture, run_logged
from orch.workers.base import HealthCache
from orch.workers.parsing import interpret_output, iter_json_events


def build_codex_argv(
    binary: str,
    model: str,
    workdir: Path,
    prompt: str,
    output_path: Path,
    sandbox: str = "workspace-write",
    approval_policy: str = "never",
    ephemeral: bool = True,
) -> list[str]:
    if not model:
        raise ValueError("Codex 必须显式指定模型，例如 gpt-6-luna")
    argv = [
        binary,
        "exec",
        "--json",
        "-m",
        model,
        "-s",
        sandbox or "workspace-write",
        "-c",
        f'approval_policy="{approval_policy or "never"}"',
        "-C",
        str(workdir),
        "-o",
        str(output_path),
    ]
    if ephemeral:
        argv.append("--ephemeral")
    argv.append(prompt)
    return argv


def interpret_codex_login(result: ProcessResult) -> Health:
    text = f"{result.stdout}\n{result.stderr}".lower()
    if result.timed_out:
        return Health(False, "登录检查超时")
    if "not logged" in text or "not signed" in text:
        return Health(False, "CLI 未登录")
    if result.exit_code == 0 or "logged in" in text:
        return Health(True, "已登录")
    return Health(False, "无法确认 Codex 登录状态")


class CodexWorker:
    name = "codex"
    kind = "cli"
    channel = "cli"

    def __init__(self, config: AppConfig, profile: AgentProfile):
        self.config = config
        self.profile = profile
        self._cache = HealthCache()

    def health(self, force: bool = False) -> Health:
        return self._cache.get(force, self._probe)

    def _probe(self) -> Health:
        binary = resolve_binary(self.config.binaries.get("codex", []))
        if not binary:
            return Health(False, "未找到 codex，可在配置里改路径")
        if not self.profile.model:
            return Health(False, "Codex 必须显式指定模型")
        result = run_capture([binary, "login", "status"], timeout=12)
        return interpret_codex_login(result)

    def run(self, ctx: RunContext) -> WorkerOutput:
        binary = resolve_binary(self.config.binaries.get("codex", []))
        if not binary:
            return WorkerOutput(status="unavailable", error="未找到 codex")
        last = ctx.log_dir / "last.txt"
        ctx.log_dir.mkdir(parents=True, exist_ok=True)
        argv = build_codex_argv(
            binary=binary,
            model=self.profile.model or "",
            workdir=ctx.workdir,
            prompt=ctx.prompt,
            output_path=last,
            sandbox=self.profile.sandbox or "workspace-write",
            approval_policy=self.profile.approval_policy or "never",
            ephemeral=self.profile.ephemeral,
        )
        ctx.emit("Codex 开始执行")
        process = run_logged(
            argv,
            cwd=ctx.workdir,
            timeout=ctx.task.timeout_s,
            cancel=ctx.cancel,
            tracker=ctx.tracker,
        )
        return interpret_output(process, iter_json_events(process.stdout), last)
