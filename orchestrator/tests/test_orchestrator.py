from __future__ import annotations

import json
import subprocess
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

import pytest

from orch.bandit import Bandit
from orch.classifier import HybridClassifier, LLMClassifier, RulesClassifier, parse_tag_json
from orch.config import load_config
from orch.judge import judge
from orch.models import AgentProfile, Health, RunContext, Task, TaskTags, Weights
from orch.process import ProcessResult, run_logged
from orch.router import route, score_agent, select_strategy
from orch.safety import workspace_allows
from orch.store import Store
from orch.workers.claude import build_claude_argv, interpret_claude_auth
from orch.workers.codex import build_codex_argv, interpret_codex_login
from orch.workers.deepseek import DeepSeekWorker, build_dsh_argv
from orch.workers.parsing import classify_failure, interpret_output, iter_json_events
from orch.worktree import WorktreeManager


def init_repo(path: Path) -> None:
    path.mkdir(parents=True, exist_ok=True)
    subprocess.check_call(["git", "init", "-q", "-b", "main"], cwd=path)
    subprocess.check_call(["git", "-C", str(path), "config", "user.email", "test@example.com"])
    subprocess.check_call(["git", "-C", str(path), "config", "user.name", "Test"])
    (path / "README.md").write_text("base\n", encoding="utf-8")
    subprocess.check_call(["git", "-C", str(path), "add", "README.md"])
    subprocess.check_call(["git", "-C", str(path), "commit", "-q", "-m", "init"])


def _profile(name, display, skill, cost, speed, vision=False, channel="cli", **skills):
    table = {"default": skill, "feature": skill, "refactor": skill, "test": skill, "review": skill}
    table.update(skills)
    return AgentProfile(
        name=name,
        display_name=display,
        kind=channel,
        channel=channel,
        cost=cost,
        speed=speed,
        supports_vision=vision,
        skills=table,
    )


def _bandit(tmp_path: Path) -> Bandit:
    return Bandit(Store(tmp_path / "history.sqlite"))


def _route(task, profiles, health, bandit, tags, queue=None, explore=False, now=0):
    return route(
        task,
        profiles,
        health,
        bandit,
        tags,
        Weights(),
        queue or (lambda _profile: 0),
        lambda _name: 0,
        now,
        explore,
    )


def test_score_formula_matches_the_written_weights():
    profile = _profile("codex", "Codex", 0.8, cost=0.4, speed=0.7)
    tags = TaskTags(type="test", difficulty="easy")
    scored = score_agent(profile, tags, success_rate=0.5, queue_depth=1, weights=Weights())
    # 0.8*0.5 - 0.15*0.4 - 0.15*(1-0.7) - 0.25*1
    assert scored.score == pytest.approx(0.4 - 0.06 - 0.045 - 0.25)


def test_router_skips_unavailable_and_explains_why(tmp_path):
    profiles = [
        _profile("codex", "Codex", 0.8, 0.4, 0.7),
        _profile("claude", "Claude Code", 0.9, 0.7, 0.5),
    ]
    health = {
        "codex": Health(True, "已登录"),
        "claude": Health(False, "CLI 未登录"),
    }
    decision = _route(Task(prompt="修一个空指针", repo="."), profiles, health, _bandit(tmp_path), TaskTags("bugfix", "medium"))
    assert decision.chosen == ["codex"]
    assert decision.skipped[0]["name"] == "claude"
    assert "未登录" in decision.explanation
    assert "Codex" in decision.explanation


def test_router_prefers_vision_and_cheap_agents(tmp_path):
    profiles = [
        AgentProfile(
            name="codex",
            display_name="Codex",
            kind="cli",
            channel="cli",
            cost=0.8,
            speed=1.0,
            supports_vision=False,
            skills={"default": 0.95, "vision": 0.2, "feature": 0.95},
        ),
        AgentProfile(
            name="antigravity",
            display_name="Antigravity",
            kind="cli",
            channel="cli",
            cost=0.5,
            speed=0.6,
            supports_vision=True,
            skills={"default": 0.7, "vision": 0.92, "feature": 0.7},
        ),
    ]
    health = {name: Health(True, "ok") for name in ("codex", "antigravity")}
    bandit = _bandit(tmp_path)
    vision = _route(
        Task(prompt="看图", repo="."),
        profiles,
        health,
        bandit,
        TaskTags("vision", "medium", needs_vision=True),
    )
    assert vision.chosen == ["antigravity"]

    expensive = AgentProfile(
        name="expensive",
        display_name="贵的",
        kind="cli",
        channel="cli",
        cost=0.8,
        speed=1.0,
        supports_vision=False,
        skills={"default": 0.95, "docs": 0.95},
    )
    cheap = AgentProfile(
        name="cheap",
        display_name="便宜的",
        kind="cli",
        channel="cli",
        cost=0.1,
        speed=1.0,
        supports_vision=False,
        skills={"default": 0.6, "docs": 0.6},
    )
    pair = [expensive, cheap]
    states = {item.name: Health(True, "ok") for item in pair}
    normal = _route(Task(prompt="写文档", repo="."), pair, states, bandit, TaskTags("docs", "medium"))
    frugal = _route(
        Task(prompt="便宜地写文档", repo="."),
        pair,
        states,
        bandit,
        TaskTags("docs", "medium", cost_sensitive=True),
    )
    assert normal.chosen == ["expensive"]
    assert frugal.chosen == ["cheap"]


def test_queue_and_preferred_agent_and_cooldown(tmp_path):
    leader = _profile("codex", "Codex", 0.9, 0.2, 1.0)
    other = _profile("deepseek", "DeepSeek", 0.7, 0.2, 1.0)
    profiles = [leader, other]
    health = {item.name: Health(True, "ok") for item in profiles}
    bandit = _bandit(tmp_path)
    busy = _route(
        Task(prompt="写功能", repo="."),
        profiles,
        health,
        bandit,
        TaskTags("feature", "medium"),
        queue=lambda profile: 4 if profile.name == "codex" else 0,
    )
    assert busy.chosen == ["deepseek"]

    preferred = _route(
        Task(prompt="写功能", repo=".", agent="deepseek"),
        profiles,
        health,
        bandit,
        TaskTags("feature", "medium"),
    )
    assert preferred.strategy == "single"
    assert preferred.chosen == ["deepseek"]
    assert preferred.fallback == ["codex"]

    cooling = route(
        Task(prompt="写功能", repo="."),
        profiles,
        health,
        bandit,
        TaskTags("feature", "medium"),
        Weights(),
        lambda _profile: 0,
        lambda name: 100 if name == "codex" else 0,
        now=10,
        explore=False,
    )
    assert cooling.chosen == ["deepseek"]
    assert any(item["name"] == "codex" and "冷却" in item["reason"] for item in cooling.skipped)


def test_strategy_selection_and_pipeline_roles(tmp_path):
    assert select_strategy(Task(prompt="x", repo="."), TaskTags("refactor", "hard"), 3)[0] == "pipeline"
    assert select_strategy(Task(prompt="x", repo="."), TaskTags("feature", "hard"), 2)[0] == "race"
    assert select_strategy(Task(prompt="x", repo="."), TaskTags("feature", "hard", cost_sensitive=True), 3)[0] == "single"
    assert select_strategy(Task(prompt="x", repo=".", strategy="race"), TaskTags("feature", "easy"), 1)[0] == "single"
    assert select_strategy(Task(prompt="x", repo=".", agent="codex"), TaskTags("refactor", "hard"), 3)[0] == "single"

    profiles = [
        AgentProfile("planner", "方案", "cli", "cli", 0.4, 0.5, False, {"default": 0.4, "plan": 0.99, "review": 0.2, "feature": 0.2}),
        AgentProfile("coder", "实现", "cli", "cli", 0.4, 0.5, False, {"default": 0.5, "plan": 0.3, "review": 0.4, "feature": 0.99}),
        AgentProfile("reviewer", "审查", "cli", "cli", 0.4, 0.5, False, {"default": 0.5, "plan": 0.3, "review": 0.99, "feature": 0.3}),
    ]
    health = {item.name: Health(True, "ok") for item in profiles}
    decision = _route(
        Task(prompt="重构", repo=".", strategy="pipeline"),
        profiles,
        health,
        _bandit(tmp_path),
        TaskTags("feature", "hard"),
    )
    assert decision.strategy == "pipeline"
    assert decision.roles == {"plan": "planner", "code": "coder", "review": "reviewer"}

    pair = [
        AgentProfile("planner", "方案", "cli", "cli", 0.2, 0.8, False, {"default": 0.4, "plan": 0.95, "review": 0.9, "feature": 0.3}),
        AgentProfile("coder", "实现", "cli", "cli", 0.2, 0.8, False, {"default": 0.4, "plan": 0.2, "review": 0.2, "feature": 0.95}),
    ]
    two = _route(
        Task(prompt="实现", repo=".", strategy="pipeline"),
        pair,
        {item.name: Health(True, "ok") for item in pair},
        _bandit(tmp_path),
        TaskTags("feature", "medium"),
    )
    assert two.strategy == "pipeline"
    assert two.roles == {"plan": "planner", "code": "coder", "review": "planner"}


def test_gui_penalty_lets_cli_win_a_tie(tmp_path):
    cli = _profile("antigravity", "Antigravity", 0.8, 0.5, 0.6, vision=True)
    gui = _profile("antigravity-gui", "Antigravity 图形界面", 0.8, 0.5, 0.6, vision=True, channel="gui")
    decision = _route(
        Task(prompt="看图", repo="."),
        [gui, cli],
        {item.name: Health(True, "ok") for item in (cli, gui)},
        _bandit(tmp_path),
        TaskTags("vision", "medium", needs_vision=True),
    )
    assert decision.chosen[0] == "antigravity"
    assert decision.ranked[0].gui_penalty == 0
    assert decision.ranked[1].gui_penalty == pytest.approx(0.05)


def test_bandit_updates_and_roundtrips(tmp_path):
    store = Store(tmp_path / "history.sqlite")
    bandit = Bandit(store)
    assert bandit.mean("codex", "test") == pytest.approx(0.5)
    bandit.update("codex", "test", True)
    assert bandit.mean("codex", "test") == pytest.approx(2 / 3)
    bandit.update("codex", "test", False)
    assert bandit.mean("codex", "test") == pytest.approx(0.5)
    assert bandit.mean("codex", "docs") == pytest.approx(0.5)
    reloaded = Bandit(Store(tmp_path / "history.sqlite"))
    assert reloaded.mean("codex", "test") == pytest.approx(0.5)
    rng = __import__("random").Random(1)
    sampler = Bandit(store, rng)
    for _ in range(20):
        draw = sampler.sample("codex", "test")
        assert 0 < draw < 1


def test_worktree_isolates_collects_and_adopts(tmp_path):
    repo = tmp_path / "repo"
    init_repo(repo)
    manager = WorktreeManager()
    tree = manager.create(repo, "task_abc", "codex", "HEAD")
    (tree.path / "hello.txt").write_text("hello\nworld\n", encoding="utf-8")
    assert not (repo / "hello.txt").exists()
    collected = manager.collect(tree)
    assert collected.files == 1
    assert collected.insertions == 2
    assert "hello" in collected.preview
    outcome = manager.adopt(repo, tree)
    assert outcome.ok, outcome.message
    assert (repo / "hello.txt").read_text(encoding="utf-8") == "hello\nworld\n"
    assert (repo / "README.md").read_text(encoding="utf-8") == "base\n"


def test_adopt_refuses_a_dirty_checkout(tmp_path):
    repo = tmp_path / "repo"
    init_repo(repo)
    manager = WorktreeManager()
    tree = manager.create(repo, "task_dirty", "codex")
    (tree.path / "extra.txt").write_text("x\n", encoding="utf-8")
    manager.collect(tree)
    (repo / "README.md").write_text("dirty\n", encoding="utf-8")
    outcome = manager.adopt(repo, tree)
    assert not outcome.ok
    assert "未提交" in outcome.message
    assert not (repo / "extra.txt").exists()
    assert (repo / "README.md").read_text(encoding="utf-8") == "dirty\n"


def test_worktree_remove(tmp_path):
    repo = tmp_path / "repo"
    init_repo(repo)
    manager = WorktreeManager()
    tree = manager.create(repo, "task_rm", "deepseek")
    manager.remove(repo, tree)
    assert not tree.path.exists()
    branches = subprocess.check_output(["git", "-C", str(repo), "branch"], text=True)
    assert "deepseek" not in branches


def test_rules_and_llm_classifier():
    rules = RulesClassifier()
    vision = rules.classify(Task(prompt="请根据这张截图修布局", repo=".", attachments=["shot.png"]))
    assert vision.needs_vision
    assert vision.type == "vision"
    refactor = rules.classify(Task(prompt="重构这几个多文件模块", repo="."))
    assert refactor.type == "refactor"
    assert refactor.difficulty == "hard"
    tests = rules.classify(Task(prompt="给解析器补单元测试", repo="."))
    assert tests.type == "test"
    assert tests.difficulty == "easy"
    cheap = rules.classify(Task(prompt="便宜地补一行注释", repo="."))
    assert cheap.cost_sensitive
    typed = rules.classify(Task(prompt="改一下", repo=".", attachments=["Sources/App.swift"]))
    assert typed.language == "swift"
    assert parse_tag_json("不是 json") is None
    parsed = parse_tag_json('好的 {"type":"bugfix","difficulty":"hard","language":"python","needs_vision":false,"cost_sensitive":true}')
    assert parsed is not None and parsed.type == "bugfix" and parsed.cost_sensitive
    hybrid = HybridClassifier(rules, LLMClassifier(lambda _prompt: "废话"))
    assert hybrid.classify(Task(prompt="修复崩溃", repo=".")).type == "bugfix"
    hybrid_ok = HybridClassifier(
        rules,
        LLMClassifier(lambda _prompt: '{"type":"docs","difficulty":"easy","language":"markdown","needs_vision":false,"cost_sensitive":false}'),
    )
    assert hybrid_ok.classify(Task(prompt="修复崩溃", repo=".")).type == "docs"


def test_codex_argv_and_event_parsing(tmp_path):
    argv = build_codex_argv(
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
        "gpt-6-luna",
        Path("/tmp/wt"),
        "加一个测试",
        tmp_path / "last.txt",
    )
    assert argv[1] == "exec"
    assert "--json" in argv
    assert argv[argv.index("-m") + 1] == "gpt-6-luna"
    assert 'approval_policy="never"' in argv
    assert "-s" in argv and argv[argv.index("-s") + 1] == "workspace-write"
    assert "--ephemeral" in argv
    with pytest.raises(ValueError):
        build_codex_argv("codex", "", Path("."), "x", Path("last.txt"))

    transcript = "\n".join(
        [
            '{"type":"thread.started"}',
            '{"type":"item.completed","item":{"type":"agent_message","text":"done"}}',
            '{"type":"turn.completed","usage":{"input_tokens":18,"output_tokens":5}}',
        ]
    )
    events = iter_json_events(transcript)
    process = ProcessResult(0, False, False, transcript, "", 1200)
    output = interpret_output(process, events)
    assert output.status == "ok"
    assert output.summary == "done"
    assert output.usage["input_tokens"] == 18

    failed = interpret_output(
        ProcessResult(1, False, False, "", "", 10),
        [{"type": "turn.failed", "error": {"message": "Authentication required"}}],
    )
    assert failed.status == "auth"
    quota = interpret_output(
        ProcessResult(1, False, False, "", "", 10),
        [{"type": "error", "message": "rate limit exceeded"}],
    )
    assert quota.status == "quota"
    assert classify_failure("", 1, timed_out=True) == "timeout"


def test_other_cli_builders_report_unavailable(tmp_path, monkeypatch):
    claude = build_claude_argv("/usr/bin/claude", "hi", Path("/work"), None, "acceptEdits")
    assert "--output-format" in claude and "json" in claude
    assert interpret_claude_auth(ProcessResult(0, False, False, '{"loggedIn": false}', "", 1)).ok is False
    assert interpret_claude_auth(ProcessResult(0, False, False, '{"loggedIn": true}', "", 1)).ok
    logged_out = interpret_codex_login(ProcessResult(1, False, False, "not logged in", "", 1))
    assert logged_out.ok is False

    binary = tmp_path / "dsh"
    binary.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    binary.chmod(0o755)
    from orch.config import config_from_mapping

    config = config_from_mapping(
        {"binaries": {"dsh": [str(binary)]}, "agents": {"deepseek": {"display_name": "DeepSeek", "kind": "cli"}}},
        home=tmp_path / "support",
    )
    worker = DeepSeekWorker(config, config.profile("deepseek"))
    monkeypatch.delenv("DEEPSEEK_API_KEY", raising=False)
    assert worker.health(force=True).ok is False
    assert "DEEPSEEK_API_KEY" in worker.health(force=True).reason
    argv = build_dsh_argv(str(binary), "hi", Path("/work"), "headless", "never")
    assert "--profile" in argv and "headless" in argv and "--json" in argv


def test_missing_binary_does_not_spawn(tmp_path):
    from orch.config import config_from_mapping
    from orch.workers.codex import CodexWorker

    config = config_from_mapping(
        {
            "binaries": {"codex": [str(tmp_path / "no-codex")]},
            "agents": {"codex": {"display_name": "Codex", "model": "gpt-6-luna", "kind": "cli"}},
        },
        home=tmp_path,
    )
    health = CodexWorker(config, config.profile("codex")).health(force=True)
    assert health.ok is False
    assert "未找到" in health.reason


def test_bundled_config_pins_codex_model_and_paths():
    config = load_config()
    codex = config.profile("codex")
    assert codex is not None
    assert codex.model == "gpt-6-luna"
    assert codex.sandbox == "workspace-write"
    assert codex.approval_policy == "never"
    assert any("ChatGPT.app" in item for item in config.binaries["codex"])
    assert any("agy" in item for item in config.binaries["agy"])
    names = {profile.name for profile in config.profiles}
    assert names == {"codex", "claude", "antigravity", "deepseek", "antigravity-gui", "minimax-gui"}
    assert config.profile("minimax-gui").implemented is False
    assert config.server_host == "127.0.0.1"


def test_workspace_guard():
    assert workspace_allows("/repo", "/repo")
    assert workspace_allows("/repo", "/repo/.orchestrator/wt/task-codex")
    assert not workspace_allows("/repo", "/repo-other")
    assert not workspace_allows("/", "/repo")
    assert not workspace_allows("", "/repo")
    assert not workspace_allows("relative", "/repo")
    assert workspace_allows("~/repo", str(Path.home() / "repo" / "child"))


def test_process_timeout_kills_the_group():
    started = time.monotonic()
    result = run_logged(["sleep", "30"], cwd=".", timeout=0.4)
    assert result.timed_out
    assert time.monotonic() - started < 5


class FakeWorker:
    def __init__(self, name, status="ok", summary="done", filename=None, body="hello\n", health_ok=True, fail_times=0):
        self.name = name
        self.kind = "cli"
        self.channel = "cli"
        self.status = status
        self.summary = summary
        self.filename = filename
        self.body = body
        self.health_ok = health_ok
        self.fail_times = fail_times
        self.calls = 0
        self.prompts = []
        self.profile = _profile(name, name, 0.8, 0.2, 0.9)

    def health(self, force=False):
        del force
        return Health(self.health_ok, "ok" if self.health_ok else "CLI 未登录")

    def run(self, ctx: RunContext):
        from orch.models import WorkerOutput

        self.calls += 1
        self.prompts.append(ctx.prompt)
        if ctx.cancel.is_set():
            return WorkerOutput(status="cancelled", error="已取消")
        if self.calls <= self.fail_times:
            return WorkerOutput(status=self.status if self.status != "ok" else "failed", error="失败")
        if self.filename:
            (ctx.workdir / self.filename).write_text(self.body, encoding="utf-8")
        return WorkerOutput(status=self.status, summary=self.summary, usage={"duration_ms": 5})


def _config(tmp_path, profiles):
    from orch.config import AppConfig

    return AppConfig(
        support_dir=tmp_path / "support",
        profiles=profiles,
        weights=Weights(),
        binaries={},
        explore=False,
        timeout_s=30,
        test_timeout_s=30,
    )


def test_runner_fallback_retry_and_adopt(tmp_path):
    from orch.runner import Orchestrator

    repo = tmp_path / "repo"
    init_repo(repo)
    primary = FakeWorker("codex", status="failed", fail_times=5)
    backup = FakeWorker("deepseek", filename="added.txt", body="added\n")
    profiles = [
        AgentProfile("codex", "Codex", "cli", "cli", 0.2, 0.9, False, {"default": 0.95, "feature": 0.95}),
        AgentProfile("deepseek", "DeepSeek", "cli", "cli", 0.2, 0.9, False, {"default": 0.4, "feature": 0.4}),
    ]
    config = _config(tmp_path, profiles)
    store = Store(config.support_dir / "history.sqlite")
    orchestrator = Orchestrator(config, store, [primary, backup])
    view = orchestrator.submit(
        Task(prompt="实现 hello", repo=str(repo), test_cmd="grep -q added added.txt", strategy="single"),
        background=False,
    )
    assert view["status"] == "finished"
    assert primary.calls == 2
    assert backup.calls == 1
    assert any(run["agent"] == "deepseek" and run["tests"]["passed"] for run in view["runs"])
    assert orchestrator.bandit.mean("deepseek", "feature") > 0.5
    winner = next(run for run in view["runs"] if run["agent"] == "deepseek")
    adopted = orchestrator.adopt(view["id"], winner["id"])
    assert adopted["status"] == "adopted"
    assert (repo / "added.txt").read_text(encoding="utf-8") == "added\n"
    assert orchestrator.bandit.mean("deepseek", "feature") > 2 / 3


def test_adopt_twice_is_rejected_and_does_not_reward_again(tmp_path):
    import pytest
    from orch.runner import Orchestrator, OrchestratorError

    repo = tmp_path / "repo"
    init_repo(repo)
    worker = FakeWorker("codex", filename="added.txt", body="added\n")
    profiles = [AgentProfile("codex", "Codex", "cli", "cli", 0.2, 0.9, False, {"default": 0.9})]
    config = _config(tmp_path, profiles)
    store = Store(config.support_dir / "history.sqlite")
    orchestrator = Orchestrator(config, store, [worker])
    view = orchestrator.submit(Task(prompt="实现 hello", repo=str(repo)), background=False)
    run = view["runs"][0]
    orchestrator.adopt(view["id"], run["id"])
    arms_before = store_arms(config)
    with pytest.raises(OrchestratorError):
        orchestrator.adopt(view["id"], run["id"])
    assert store_arms(config) == arms_before


def store_arms(config):
    import sqlite3

    conn = sqlite3.connect(config.support_dir / "history.sqlite")
    try:
        return conn.execute("SELECT agent, task_type, alpha, beta FROM bandit_arms ORDER BY 1, 2").fetchall()
    finally:
        conn.close()


def test_race_judge_prefers_the_run_whose_tests_pass(tmp_path):
    from orch.runner import Orchestrator

    repo = tmp_path / "repo"
    init_repo(repo)
    good = FakeWorker("good", filename="ok.txt", body="ok\n", summary="good")
    bad = FakeWorker("bad", filename="ok.txt", body="no\n", summary="bad")
    profiles = [
        AgentProfile("good", "好的", "cli", "cli", 0.3, 0.8, False, {"default": 0.8, "feature": 0.8}),
        AgentProfile("bad", "差的", "cli", "cli", 0.3, 0.8, False, {"default": 0.79, "feature": 0.79}),
    ]
    config = _config(tmp_path, profiles)
    orchestrator = Orchestrator(config, Store(config.support_dir / "history.sqlite"), [good, bad])
    view = orchestrator.submit(
        Task(prompt="实现", repo=str(repo), test_cmd="grep -qx ok ok.txt", strategy="race"),
        background=False,
    )
    assert view["strategy"] == "race"
    assert view["status"] == "finished"
    winner = next(run for run in view["runs"] if run["id"] == view["winner_run_id"])
    assert winner["agent"] == "good"
    assert winner["tests"]["passed"] is True
    ranked = judge(view["runs"])
    assert ranked == view["winner_run_id"]


def test_pipeline_passes_the_plan_to_the_coder(tmp_path):
    from orch.runner import Orchestrator

    repo = tmp_path / "repo"
    init_repo(repo)
    planner = FakeWorker("planner", summary="先写 hello.txt")
    coder = FakeWorker("coder", filename="hello.txt", body="hello\n")
    profiles = [
        AgentProfile("planner", "方案", "cli", "cli", 0.4, 0.5, False, {"default": 0.4, "plan": 0.99, "review": 0.99, "feature": 0.2}),
        AgentProfile("coder", "实现", "cli", "cli", 0.4, 0.5, False, {"default": 0.5, "plan": 0.2, "review": 0.3, "feature": 0.99}),
    ]
    config = _config(tmp_path, profiles)
    orchestrator = Orchestrator(config, Store(config.support_dir / "history.sqlite"), [planner, coder])
    view = orchestrator.submit(
        Task(prompt="实现一个文件", repo=str(repo), strategy="pipeline"),
        background=False,
    )
    assert view["status"] == "finished"
    assert any("先写 hello.txt" in prompt for prompt in coder.prompts)
    assert (orchestrator.worktrees and True)
    code = next(run for run in view["runs"] if run["role"] == "code")
    assert code["diff_stats"]["files"] == 1
    assert code["adoptable"] is True


def test_http_sse_and_adopt(tmp_path):
    from orch.runner import Orchestrator
    from orch.server import serve

    repo = tmp_path / "repo"
    init_repo(repo)
    worker = FakeWorker("codex", filename="from-api.txt", body="api\n")
    profile = AgentProfile("codex", "Codex", "cli", "cli", 0.2, 0.9, False, {"default": 0.9, "feature": 0.9})
    config = _config(tmp_path, [profile])
    orchestrator = Orchestrator(config, Store(config.support_dir / "history.sqlite"), [worker])
    httpd = serve(orchestrator, host="127.0.0.1", port=0)
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()
    try:
        host, port = httpd.server_address
        token = (config.support_dir / "orchestrator.token").read_text(encoding="utf-8").strip()
        base = f"http://{host}:{port}"

        def request(method, path, payload=None, token_header=token):
            data = None if payload is None else json.dumps(payload).encode()
            headers = {}
            if token_header is not None:
                headers["X-Orch-Token"] = token_header
            if data is not None:
                headers["Content-Type"] = "application/json"
            req = urllib.request.Request(base + path, data=data, headers=headers, method=method)
            with urllib.request.urlopen(req) as response:
                return response.status, json.loads(response.read().decode())

        health = urllib.request.urlopen(base + "/health", timeout=2)
        assert health.status == 200
        with pytest.raises(urllib.error.HTTPError) as denied:
            request("GET", "/agents", token_header="nope")
        assert denied.value.code == 401

        status, created = request(
            "POST",
            "/tasks",
            {"prompt": "实现接口", "repo": str(repo), "test_cmd": "grep -q api from-api.txt", "strategy": "single"},
        )
        assert status == 202
        task_id = created["task"]["id"]

        # The stream should include the terminal event even if the task already finished.
        stream_req = urllib.request.Request(
            base + f"/tasks/{task_id}/events",
            headers={"X-Orch-Token": token},
        )
        deadline = time.time() + 10
        view = None
        while time.time() < deadline:
            _, payload = request("GET", f"/tasks/{task_id}")
            view = payload["task"]
            if view["status"] in {"finished", "failed"}:
                break
            time.sleep(0.05)
        assert view is not None and view["status"] == "finished"
        with urllib.request.urlopen(stream_req, timeout=5) as stream:
            body = stream.read().decode()
        assert "task_finished" in body
        run_id = view["runs"][0]["id"]
        _, adopted = request("POST", f"/tasks/{task_id}/adopt", {"run_id": run_id})
        assert adopted["task"]["status"] == "adopted"
        assert (repo / "from-api.txt").read_text(encoding="utf-8") == "api\n"
    finally:
        httpd.shutdown()
        httpd.server_close()


def test_cancel_is_not_reported_as_failure(tmp_path):
    from orch.models import WorkerOutput
    from orch.runner import Orchestrator

    class WaitWorker:
        def __init__(self):
            self.name = "codex"
            self.kind = "cli"
            self.channel = "cli"
            self.started = threading.Event()

        def health(self, force=False):
            del force
            return Health(True, "已登录")

        def run(self, ctx: RunContext):
            self.started.set()
            while not ctx.cancel.wait(0.02):
                pass
            return WorkerOutput(status="failed", error="killed")

    repo = tmp_path / "repo"
    init_repo(repo)
    worker = WaitWorker()
    profile = AgentProfile("codex", "Codex", "cli", "cli", 0.2, 0.9, False, {"default": 0.9, "feature": 0.9})
    config = _config(tmp_path, [profile])
    orchestrator = Orchestrator(config, Store(config.support_dir / "history.sqlite"), [worker])
    view = orchestrator.submit(Task(prompt="实现 hello", repo=str(repo), strategy="single"), background=True)
    assert worker.started.wait(3)
    orchestrator.cancel(view["id"])
    deadline = time.time() + 5
    latest = view
    while time.time() < deadline:
        latest = orchestrator.store.task_view(view["id"])
        if latest["status"] == "cancelled":
            break
        time.sleep(0.05)
    assert latest["status"] == "cancelled"
    assert latest["error"] == "已取消"
    assert latest["runs"]
    assert not Path(latest["runs"][0]["worktree"]).exists()


def test_agents_view_hides_cooldown(tmp_path):
    from orch.runner import Orchestrator

    profile = AgentProfile("codex", "Codex", "cli", "cli", 0.2, 0.9, False, {"default": 0.9})
    config = _config(tmp_path, [profile])
    store = Store(config.support_dir / "history.sqlite")
    until = time.time() + 3600
    store.set_cooldown("codex", until, "quota")
    orchestrator = Orchestrator(config, store, [FakeWorker("codex")])
    row = next(item for item in orchestrator.agents_view() if item["name"] == "codex")
    assert row["available"] is False
    assert row["reason"].startswith("额度冷却中，到 ")
    assert row["cooldown_until"]


def test_explanation_shows_mean_and_observation_count(tmp_path):
    profile = _profile("codex", "Codex", 0.8, 0.4, 0.7)
    bandit = _bandit(tmp_path)
    bandit.update("codex", "feature", True)
    bandit.update("codex", "feature", True)
    decision = _route(
        Task(prompt="实现", repo="."),
        [profile],
        {"codex": Health(True, "ok")},
        bandit,
        TaskTags("feature", "medium"),
        explore=True,
    )
    assert decision.ranked[0].success_mean == pytest.approx(0.75)
    assert decision.ranked[0].observations == 2
    assert "后验均值 0.75" in decision.explanation
    assert "观察 2 次" in decision.explanation
    assert decision.ranked[0].sampled is True


def test_failed_run_is_removed_and_gc_sweeps_leftover_branches(tmp_path):
    from orch.runner import Orchestrator

    repo = tmp_path / "repo"
    init_repo(repo)
    failing = FakeWorker("codex", status="failed", fail_times=5)
    profile = AgentProfile("codex", "Codex", "cli", "cli", 0.2, 0.9, False, {"default": 0.9, "feature": 0.9})
    config = _config(tmp_path, [profile])
    orchestrator = Orchestrator(config, Store(config.support_dir / "history.sqlite"), [failing])
    view = orchestrator.submit(Task(prompt="实现 hello", repo=str(repo)), background=False)
    assert view["status"] == "failed"
    assert view["runs"]
    assert not Path(view["runs"][0]["worktree"]).exists()
    branches = subprocess.check_output(["git", "-C", str(repo), "branch"], text=True)
    assert "orch/" not in branches
    subprocess.check_call(["git", "-C", str(repo), "branch", "orch/leftover"])
    preview = orchestrator.gc(repo)
    assert preview["dry_run"] is True
    assert preview["removed"] == []
    assert "orch/leftover" in preview["kept_unknown"]
    applied = orchestrator.gc(repo, apply=True)
    assert "orch/leftover" in applied["kept_unknown"]
    assert "orch/leftover" not in applied["removed"]
    branches = subprocess.check_output(["git", "-C", str(repo), "branch"], text=True)
    assert "orch/leftover" in branches


def _script(path: Path, body: str) -> Path:
    path.write_text(body, encoding="utf-8")
    path.chmod(0o755)
    return path


def test_script_agents_race_and_pipeline(tmp_path):
    from orch.runner import Orchestrator
    from orch.workers import build_workers

    good = _script(tmp_path / "good.sh", "#!/bin/sh\nprintf 'ok\\n' > ok.txt\nprintf 'good\\n'\n")
    bad = _script(tmp_path / "bad.sh", "#!/bin/sh\nprintf 'no\\n' > ok.txt\nprintf 'bad\\n'\n")
    plan = _script(tmp_path / "plan.sh", "#!/bin/sh\nprintf 'PLAN-MARKER\\n'\n")
    code = _script(
        tmp_path / "code.sh",
        "#!/bin/sh\nif printf '%s' \"$ORCH_PROMPT\" | grep -q PLAN-MARKER; then printf 'hello\\n' > hello.txt; fi\nprintf 'coded\\n'\n",
    )
    review = _script(tmp_path / "review.sh", "#!/bin/sh\nprintf 'LGTM\\n'\n")
    repo = tmp_path / "repo"
    init_repo(repo)

    def profile(name, display, script, **skills):
        table = {"default": 0.5, "feature": 0.5, "review": 0.5, "test": 0.5}
        table.update(skills)
        return AgentProfile(name, display, "cli", "cli", 0.1, 0.9, False, table, script=str(script))

    race_profiles = [
        profile("good", "好的", good, feature=0.8, review=0.2),
        profile("bad", "差的", bad, feature=0.79, review=0.2),
    ]
    config = _config(tmp_path / "race", race_profiles)
    race = Orchestrator(
        config,
        Store(config.support_dir / "history.sqlite"),
        build_workers(config),
    )
    view = race.submit(
        Task(prompt="实现", repo=str(repo), test_cmd="grep -qx ok ok.txt", strategy="race"),
        background=False,
    )
    assert view["status"] == "finished"
    assert view["strategy"] == "race"
    winner = next(run for run in view["runs"] if run["id"] == view["winner_run_id"])
    assert winner["agent"] == "good"
    assert winner["tests"]["passed"] is True
    loser = next(run for run in view["runs"] if run["agent"] == "bad")
    assert loser["tests"]["passed"] is False

    pipe_profiles = [
        profile("planner", "方案", plan, plan=0.99, review=0.2, feature=0.2),
        profile("coder", "实现", code, plan=0.2, review=0.3, feature=0.99),
        profile("reviewer", "审查", review, plan=0.2, review=0.9, feature=0.3),
    ]
    pipe_config = _config(tmp_path / "pipe", pipe_profiles)
    pipeline = Orchestrator(
        pipe_config,
        Store(pipe_config.support_dir / "history.sqlite"),
        build_workers(pipe_config),
    )
    piped = pipeline.submit(Task(prompt="实现一个文件", repo=str(repo), strategy="pipeline"), background=False)
    assert piped["status"] == "finished"
    plan_run = next(run for run in piped["runs"] if run["role"] == "plan")
    code_run = next(run for run in piped["runs"] if run["role"] == "code")
    review_run = next(run for run in piped["runs"] if run["role"] == "review")
    assert "PLAN-MARKER" in plan_run["summary"]
    assert not Path(plan_run["worktree"]).exists()
    assert code_run["diff_stats"]["files"] == 1
    assert Path(code_run["worktree"]).exists()
    assert "LGTM" in review_run["summary"]
    assert not Path(review_run["worktree"]).exists()


def test_gui_dry_run_does_not_send(tmp_path):
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    from orch.workers.gui import gui_dry_run

    class Handler(BaseHTTPRequestHandler):
        posted = {}

        def do_POST(self):
            length = int(self.headers.get("Content-Length") or 0)
            Handler.posted = json.loads(self.rfile.read(length) or b"{}")
            self._json({"id": Handler.posted.get("id"), "state": "queued"})

        def do_GET(self):
            self._json({"state": "finished", "progress": "试运行：已找到 AXComboBox「Message input」", "dry_run": True})

        def _json(self, payload):
            body = json.dumps(payload).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, fmt, *args):
            return

    httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()
    try:
        config = _config(tmp_path, [])
        config.gui_host = "127.0.0.1"
        config.gui_port = httpd.server_address[1]
        snap = gui_dry_run(config, "antigravity", timeout=5)
        assert Handler.posted["dry_run"] is True
        assert Handler.posted["prompt"] == ""
        assert Handler.posted["agent"] == "antigravity"
        assert snap["state"] == "finished"
        assert "已找到" in snap["progress"]
    finally:
        httpd.shutdown()
        httpd.server_close()


def test_two_agents_still_run_plan_code_and_review(tmp_path):
    from orch.runner import Orchestrator
    from orch.workers import build_workers

    planner = _script(
        tmp_path / "planner.sh",
        "#!/bin/sh\nif printf '%s' \"$ORCH_PROMPT\" | grep -q 审查; then printf 'LGTM\\n'; else printf 'PLAN-MARKER\\n'; fi\n",
    )
    coder = _script(
        tmp_path / "coder.sh",
        "#!/bin/sh\nif printf '%s' \"$ORCH_PROMPT\" | grep -q PLAN-MARKER; then printf 'hello\\n' > hello.txt; fi\nprintf 'coded\\n'\n",
    )
    repo = tmp_path / "repo"
    init_repo(repo)

    def profile(name, display, script, **skills):
        table = {"default": 0.4, "feature": 0.4, "review": 0.4, "plan": 0.4}
        table.update(skills)
        return AgentProfile(name, display, "cli", "cli", 0.1, 0.9, False, table, script=str(script))

    profiles = [
        profile("planner", "方案", planner, plan=0.95, review=0.9, feature=0.2),
        profile("coder", "实现", coder, plan=0.2, review=0.2, feature=0.95),
    ]
    config = _config(tmp_path / "support", profiles)
    orchestrator = Orchestrator(config, Store(config.support_dir / "history.sqlite"), build_workers(config))
    view = orchestrator.submit(Task(prompt="实现一个文件", repo=str(repo), strategy="pipeline"), background=False)
    assert view["status"] == "finished"
    assert view["roles"] == {"plan": "planner", "code": "coder", "review": "planner"}
    roles = {run["role"]: run for run in view["runs"]}
    assert set(roles) == {"plan", "code", "review"}
    assert "PLAN-MARKER" in roles["plan"]["summary"]
    assert roles["code"]["diff_stats"]["files"] == 1
    assert "LGTM" in roles["review"]["summary"]
    assert roles["plan"]["worktree"] != roles["review"]["worktree"]


def test_failed_tests_and_empty_diff_fail_single_and_race(tmp_path):
    from orch.runner import Orchestrator

    repo = tmp_path / "repo"
    init_repo(repo)
    empty = FakeWorker("codex")
    profile = AgentProfile("codex", "Codex", "cli", "cli", 0.2, 0.9, False, {"default": 0.9, "feature": 0.9})
    config = _config(tmp_path / "single", [profile])
    single = Orchestrator(config, Store(config.support_dir / "history.sqlite"), [empty])
    view = single.submit(
        Task(prompt="实现", repo=str(repo), test_cmd="grep -q nope nope.txt", strategy="single"),
        background=False,
    )
    assert view["status"] == "failed"
    assert view["error"] == "测试没有通过，也没有产生代码改动"

    writer = FakeWorker("codex", filename="kept.txt", body="kept\n")
    kept_config = _config(tmp_path / "kept", [profile])
    kept = Orchestrator(kept_config, Store(kept_config.support_dir / "history.sqlite"), [writer])
    kept_view = kept.submit(
        Task(prompt="实现", repo=str(repo), test_cmd="grep -q nope kept.txt", strategy="single"),
        background=False,
    )
    assert kept_view["status"] == "finished"
    assert kept_view["runs"][0]["diff_stats"]["files"] == 1

    first = FakeWorker("one")
    second = FakeWorker("two")
    race_profiles = [
        AgentProfile("one", "甲", "cli", "cli", 0.2, 0.9, False, {"default": 0.8, "feature": 0.8}),
        AgentProfile("two", "乙", "cli", "cli", 0.2, 0.9, False, {"default": 0.7, "feature": 0.7}),
    ]
    race_config = _config(tmp_path / "race", race_profiles)
    race = Orchestrator(race_config, Store(race_config.support_dir / "history.sqlite"), [first, second])
    raced = race.submit(
        Task(prompt="实现", repo=str(repo), test_cmd="grep -q nope nope.txt", strategy="race"),
        background=False,
    )
    assert raced["strategy"] == "race"
    assert raced["status"] == "failed"
    assert raced["error"] == "测试没有通过，也没有产生代码改动"
    assert all(run["diff_stats"]["files"] == 0 for run in raced["runs"])
    assert all(run["adoptable"] is False for run in raced["runs"])
    assert kept_view["runs"][0]["adoptable"] is True


def test_gc_keeps_unknown_worktrees_and_dry_run_is_the_default(tmp_path):
    from orch.runner import Orchestrator
    from orch.worktree import WorktreeManager

    repo = tmp_path / "repo"
    init_repo(repo)
    manager = WorktreeManager()
    disposable = manager.create(repo, "task_old", "codex")
    (disposable.path / "old.txt").write_text("old\n", encoding="utf-8")
    waiting = manager.create(repo, "task_race", "good")
    (waiting.path / "keep.txt").write_text("keep\n", encoding="utf-8")

    config = _config(tmp_path / "known", [])
    store = Store(config.support_dir / "history.sqlite")
    task = Task(prompt="旧的失败", repo=str(repo), id="task_old")
    store.create_task(task)
    store.set_task_status(task.id, "failed", error="失败")
    store.create_run(
        {
            "id": "run_old",
            "task_id": task.id,
            "agent": "codex",
            "display_name": "Codex",
            "role": "single",
            "status": "failed",
            "worktree": str(disposable.path),
            "branch": disposable.branch,
            "base_sha": disposable.base_sha,
            "adoptable": False,
            "started_at": "2026-01-01T00:00:00Z",
        }
    )
    orchestrator = Orchestrator(config, store, [])
    preview = orchestrator.gc(repo)
    assert preview["dry_run"] is True
    assert preview["removed"] == []
    assert str(disposable.path) in preview["would_remove"]
    assert disposable.branch in preview["would_remove"]
    assert str(waiting.path) in preview["kept_unknown"]
    assert disposable.path.exists() and waiting.path.exists()

    applied = orchestrator.gc(repo, apply=True)
    assert str(disposable.path) in applied["removed"]
    assert not disposable.path.exists()
    assert waiting.path.exists()
    branches = subprocess.check_output(["git", "-C", str(repo), "branch"], text=True)
    assert disposable.branch not in branches
    assert waiting.branch in branches

    empty = Orchestrator(_config(tmp_path / "empty", []), Store(tmp_path / "empty" / "history.sqlite"), [])
    wiped = empty.gc(repo, apply=True)
    assert wiped["removed"] == []
    assert str(waiting.path) in wiped["kept_unknown"]
    assert waiting.path.exists()


def test_mock_script_loads_from_config(tmp_path):
    from orch.workers import build_workers

    script = _script(tmp_path / "mock.sh", "#!/bin/sh\nprintf 'hi\\n'\n")
    config_file = tmp_path / "agents.yaml"
    config_file.write_text(
        "mocks:\n"
        "  - name: mock-a\n"
        "    display_name: 演示甲\n"
        f"    script: {script}\n"
        "    cost: 0.1\n"
        "    speed: 0.9\n"
        "    skills:\n"
        "      default: 0.8\n",
        encoding="utf-8",
    )
    config = load_config(config_file, support=tmp_path / "support")
    workers = build_workers(config)
    mock = next(worker for worker in workers if worker.name == "mock-a")
    assert mock.health().ok
    assert mock.profile.display_name == "演示甲"


def test_ok_run_without_a_diff_is_not_adoptable(tmp_path):
    from orch.runner import Orchestrator, _run_is_adoptable

    assert _run_is_adoptable("single", "ok", 0) is False
    assert _run_is_adoptable("single", "ok", 1) is True
    assert _run_is_adoptable("code", "failed", 2) is True
    assert _run_is_adoptable("plan", "ok", 3) is False
    assert _run_is_adoptable("single", "cancelled", 4) is False

    repo = tmp_path / "repo"
    init_repo(repo)
    worker = FakeWorker("codex", summary="没有改动")
    profile = AgentProfile("codex", "Codex", "cli", "cli", 0.2, 0.9, False, {"default": 0.9})
    config = _config(tmp_path, [profile])
    orchestrator = Orchestrator(config, Store(config.support_dir / "history.sqlite"), [worker])
    view = orchestrator.submit(Task(prompt="看看就好", repo=str(repo), strategy="single"), background=False)
    assert view["status"] == "finished"
    run = view["runs"][0]
    assert run["status"] == "ok"
    assert run["diff_stats"]["files"] == 0
    assert run["adoptable"] is False
    assert run["worktree"]
    assert not Path(run["worktree"]).exists()


def test_serve_token_comes_from_the_environment(tmp_path, monkeypatch):
    from orch.server import ensure_token

    path = tmp_path / "support" / "orchestrator.token"
    path.parent.mkdir(parents=True)
    path.write_text("old-token\n", encoding="utf-8")
    monkeypatch.setenv("AI_STAGE_ORCH_TOKEN", "shared-token")
    assert ensure_token(path) == "shared-token"
    assert path.read_text(encoding="utf-8").strip() == "shared-token"
    assert path.stat().st_mode & 0o777 == 0o600
    monkeypatch.delenv("AI_STAGE_ORCH_TOKEN")
    path.write_text("kept\n", encoding="utf-8")
    assert ensure_token(path) == "kept"
