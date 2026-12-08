from __future__ import annotations

import json
import socket
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from orch.bandit import Bandit
from orch.config import load_clients, load_config
from orch.deepseek import API_URL, MODEL, build_request, parse_router_json
from orch.models import Health, Task
from orch.router import classify_rules, route
from orch.runner import Orchestrator, build_prompt
from orch.server import ensure_token
from orch.store import Store
from orch.workers.gui import GuiRequest, classify_transport, probe_health


def test_client_profiles_cover_the_desktop_apps():
    clients = {item.id: item for item in load_clients()}
    assert set(clients) == {"antigravity", "codex", "deepseek", "minimax", "claude"}
    assert clients["claude"].enabled is False
    assert "Organization disabled" in clients["claude"].disabled_reason
    antigravity = clients["antigravity"].raw
    assert antigravity["new_chat"]["menu"] == ["File", "New Chat"]
    assert antigravity["input"]["role"] == "AXComboBox"
    assert antigravity["input"]["description"] == "Message input"
    assert antigravity["send"]["labels"] == ["Send", "发送"]
    assert clients["codex"].raw["mode"]["option"] == "Codex"
    assert clients["codex"].raw["mode"]["skip_when_contains"] == "current mode: Codex"
    assert clients["codex"].raw["input"]["descriptions"] == ["Do anything", "Work with ChatGPT"]
    assert clients["deepseek"].raw["new_chat"]["buttons"] == ["New session"]
    assert clients["deepseek"].raw["input"]["descriptions"][0] == "Describe what you want to build"
    assert clients["deepseek"].raw["completion"]["kind"] == "lock_gone"
    assert clients["minimax"].raw["input"]["empty_unreliable"] is True
    assert "新建任务" in clients["minimax"].raw["new_chat"]["buttons"]
    root = Path(__file__).resolve().parents[2]
    swift = (root / "Sources" / "AIStageCore" / "BundledClients.swift").read_text(encoding="utf-8")
    start = swift.index('#"""\n') + len('#"""\n')
    end = swift.index('\n"""#', start)
    embedded = json.loads(swift[start:end])
    assert embedded == json.loads((root / "orchestrator" / "config" / "clients.json").read_text(encoding="utf-8"))


def test_deepseek_request_uses_chat_completions():
    request = build_request("test-key", [{"role": "user", "content": "hi"}])
    assert request.full_url == API_URL
    assert json.loads(request.data)["model"] == MODEL
    assert request.get_header("Authorization") == "Bearer test-key"
    parsed = parse_router_json('```json\n{"clients":["codex"],"strategy":"single","reason":"适合"}\n```')
    assert parsed["clients"] == ["codex"]


def test_router_asks_deepseek_and_falls_back_without_a_key(tmp_path):
    config = load_config()
    health = {profile.name: Health(True, "就绪") for profile in config.profiles if profile.implemented}
    bandit = Bandit(Store(tmp_path / "bandit.sqlite"))

    def fake(key, messages, timeout=20):
        assert key == "test-key"
        assert "sk-" not in json.dumps(messages)
        return '{"clients":["codex","antigravity"],"strategy":"race","reason":"两个都适合"}'

    task = Task(prompt="实现一个导出功能", strategy="auto")
    decided = route(
        task,
        config.profiles,
        health,
        bandit,
        config.weights,
        api_key="test-key",
        explore=False,
        disabled_reasons={client.id: client.disabled_reason for client in config.clients},
        complete=fake,
    )
    assert decided.source == "deepseek"
    assert decided.strategy == "race"
    assert decided.chosen == ["codex", "antigravity"]
    assert "两个都适合" in decided.explanation
    assert "0." not in decided.explanation
    assert all(item.name != "claude" for item in decided.ranked)
    assert any(item["name"] == "claude" for item in decided.skipped)

    fallback = route(
        task,
        config.profiles,
        health,
        bandit,
        config.weights,
        api_key="",
        explore=False,
        disabled_reasons={client.id: client.disabled_reason for client in config.clients},
        complete=fake,
    )
    assert fallback.source == "rules"
    assert fallback.chosen
    assert "DeepSeek" in fallback.explanation
    assert "claude" not in fallback.chosen
    assert classify_rules("给这个函数补测试").type == "test"


class ReadyBridge:
    def __init__(self, config):
        self.calls: list[GuiRequest] = []
        self._config = config

    def statuses(self):
        data = {"_bridge": {"reachable": True, "kind": "ok"}}
        for client in self._config.clients:
            data[client.id] = {
                "installed": True,
                "trusted": True,
                "allow_send": client.enabled,
                "running": False,
            }
        return data

    def run(self, request, cancel):
        self.calls.append(request)
        if cancel.is_set():
            from orch.models import WorkerOutput

            return WorkerOutput(status="cancelled", error="已取消")
        from orch.models import WorkerOutput

        return WorkerOutput(status="ok", summary=f"回复:{request.client_id}:{request.prompt}")


def _orchestrator(tmp_path, monkeypatch=None):
    config = load_config(support=tmp_path)
    config.explore = False
    bridge = ReadyBridge(config)
    return Orchestrator(config, Store(tmp_path / "history.sqlite"), bridge), bridge


def test_gui_strategies_do_not_need_a_git_repo(tmp_path):
    orchestrator, bridge = _orchestrator(tmp_path)
    single = orchestrator.submit(Task(prompt="写一段说明", strategy="single", agent="deepseek"), background=False)
    assert single["status"] == "finished"
    assert single["project"] == ""
    assert bridge.calls[0].project == ""
    assert "写一段说明" in bridge.calls[0].prompt
    assert bridge.calls[0].client_id == "deepseek"
    assert "worktree" not in (single["runs"][0].get("worktree") or "")

    race = orchestrator.submit(Task(prompt="比较两种实现，哪个更好", strategy="race"), background=False)
    assert race["status"] == "finished"
    assert race["strategy"] == "race"
    assert len([run for run in race["runs"] if run["role"] == "race"]) >= 2

    before = len(bridge.calls)
    piped = orchestrator.submit(Task(prompt="给导出加一个方案然后做出来", strategy="pipeline"), background=False)
    assert piped["status"] == "finished"
    stages = bridge.calls[before:]
    assert [call.profile["id"] if False else call.client_id for call in stages]
    assert any("方案" in call.prompt for call in stages[1:])
    assert stages[0].prompt.split("任务：", 1)[-1].strip() in stages[1].prompt


def test_identical_submit_within_a_few_seconds_is_reused(tmp_path):
    config = load_config(support=tmp_path)
    config.explore = False

    class BlockingBridge(ReadyBridge):
        def __init__(self, config):
            super().__init__(config)
            self.started = threading.Event()
            self.release = threading.Event()

        def run(self, request, cancel):
            self.calls.append(request)
            self.started.set()
            self.release.wait(2)
            from orch.models import WorkerOutput

            return WorkerOutput(status="ok", summary="一次就够")

    bridge = BlockingBridge(config)
    orchestrator = Orchestrator(config, Store(tmp_path / "history.sqlite"), bridge)
    task = Task(prompt="不要重复提交", strategy="single", agent="codex")
    first = orchestrator.submit(task, background=True)
    assert bridge.started.wait(2)
    second = orchestrator.submit(Task(prompt="不要重复提交", strategy="single", agent="codex"), background=True)
    third = orchestrator.submit(Task(prompt="不要重复提交", strategy="single", agent="codex"), background=True)
    assert second["id"] == first["id"]
    assert third["id"] == first["id"]
    assert len(bridge.calls) == 1
    bridge.release.set()


def test_feedback_updates_the_bandit(tmp_path):
    orchestrator, _bridge = _orchestrator(tmp_path)
    view = orchestrator.submit(Task(prompt="写一段说明", strategy="single", agent="codex"), background=False)
    run_id = view["runs"][0]["id"]
    updated = orchestrator.feedback(view["id"], run_id, "up")
    assert updated["runs"][0]["usage"]["vote"] == "up"
    assert orchestrator.bandit.observations("codex", "docs") == 1


def test_probe_tells_refused_from_timeout_and_retries_400():
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    kind, message = probe_health(f"http://127.0.0.1:{port}/health", timeout=0.4, retries=0)
    assert kind == "refused"
    assert "没开" in message

    class Quiet(BaseHTTPRequestHandler):
        def handle(self):
            time_hold = threading.Event()
            time_hold.wait(0.6)

        def log_message(self, fmt, *args):
            return

    held = ThreadingHTTPServer(("127.0.0.1", 0), Quiet)
    thread = threading.Thread(target=held.serve_forever, daemon=True)
    thread.start()
    try:
        kind, message = probe_health(f"http://127.0.0.1:{held.server_address[1]}/health", timeout=0.2, retries=0)
        assert kind == "timeout"
        assert "超时" in message
    finally:
        held.shutdown()

    class Flaky(BaseHTTPRequestHandler):
        hits = 0

        def do_GET(self):
            Flaky.hits += 1
            if Flaky.hits < 3:
                body = b"{}"
                self.send_response(400)
            else:
                body = b'{"ok":true}'
                self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, fmt, *args):
            return

    flaky = ThreadingHTTPServer(("127.0.0.1", 0), Flaky)
    threading.Thread(target=flaky.serve_forever, daemon=True).start()
    try:
        kind, _message = probe_health(f"http://127.0.0.1:{flaky.server_address[1]}/health", timeout=1.5, retries=2)
        assert kind == "ok"
        assert Flaky.hits == 3
    finally:
        flaky.shutdown()


def test_project_is_optional_context_and_token_comes_from_the_environment(tmp_path, monkeypatch):
    prompt = build_prompt(Task(prompt="看看", project="/tmp/demo"))
    assert "/tmp/demo" in prompt
    assert "看看" in prompt
    bare = build_prompt(Task(prompt="看看"))
    assert "项目目录" not in bare

    path = tmp_path / "orchestrator.token"
    path.write_text("old-token\n", encoding="utf-8")
    monkeypatch.setenv("AI_STAGE_ORCH_TOKEN", "shared-token")
    assert ensure_token(path) == "shared-token"
    assert "shared-token" == path.read_text(encoding="utf-8").strip()
    monkeypatch.delenv("AI_STAGE_ORCH_TOKEN")


def test_classify_transport_connection_refused():
    import urllib.error

    assert classify_transport(TimeoutError("timed out")) == "timeout"
    assert classify_transport(urllib.error.URLError(ConnectionRefusedError(61, "Connection refused"))) == "refused"
