from __future__ import annotations

import os

from orch.binaries import resolve_binary
from orch.config import AppConfig
from orch.models import AgentProfile, Health, RunContext, WorkerOutput
from orch.process import run_logged
from orch.workers.base import HealthCache
from orch.workers.parsing import interpret_output, iter_json_events


def build_dsh_argv(binary: str, prompt: str, workdir, profile: str | None, approval_policy: str | None) -> list[str]:
    return [
        binary,
        "--profile",
        profile or "headless",
        "--json",
        "--approval-policy",
        approval_policy or "never",
        "--add-dir",
        str(workdir),
        prompt,
    ]


class DeepSeekWorker:
    name = "deepseek"
    kind = "cli"
    channel = "cli"

    def __init__(self, config: AppConfig, profile: AgentProfile):
        self.config = config
        self.profile = profile
        self._cache = HealthCache()

    def health(self, force: bool = False) -> Health:
        return self._cache.get(force, self._probe)

    def _probe(self) -> Health:
        binary = resolve_binary(self.config.binaries.get("dsh", []))
        if not binary:
            return Health(False, "未找到 dsh，可在配置里改路径")
        if not os.environ.get(self.config.deepseek_key_env):
            return Health(False, f"缺少 {self.config.deepseek_key_env}")
        return Health(True, "已配置 API key")

    def run(self, ctx: RunContext) -> WorkerOutput:
        binary = resolve_binary(self.config.binaries.get("dsh", []))
        if not binary:
            return WorkerOutput(status="unavailable", error="未找到 dsh")
        key_name = self.config.deepseek_key_env
        if not os.environ.get(key_name):
            return WorkerOutput(status="auth", error=f"缺少 {key_name}")
        argv = build_dsh_argv(
            binary,
            ctx.prompt,
            ctx.workdir,
            self.profile.cli_profile,
            self.profile.approval_policy,
        )
        ctx.emit("DeepSeek 开始执行")
        process = run_logged(
            argv,
            cwd=ctx.workdir,
            timeout=ctx.task.timeout_s,
            cancel=ctx.cancel,
            tracker=ctx.tracker,
        )
        output = interpret_output(process, iter_json_events(process.stdout))
        secret = os.environ.get(key_name) or ""
        if secret and len(secret) >= 6:
            output.log = output.log.replace(secret, "***")
            output.summary = output.summary.replace(secret, "***")
            if output.error:
                output.error = output.error.replace(secret, "***")
        return output
