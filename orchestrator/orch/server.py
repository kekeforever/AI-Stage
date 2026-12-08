from __future__ import annotations

import hmac
import json
import os
import queue
import secrets
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

from orch.models import Task
from orch.runner import Orchestrator, OrchestratorError

_LOOPBACK = {"127.0.0.1", "localhost", "::1"}
_MAX_BODY = 2_000_000


class OrchestratorHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, address: tuple[str, int], orchestrator: Orchestrator, token: str):
        self.orchestrator = orchestrator
        self.token = token
        super().__init__(address, OrchestratorHandler)


class OrchestratorHandler(BaseHTTPRequestHandler):
    # 1.0 so the event stream can omit Content-Length without chunked framing.
    protocol_version = "HTTP/1.0"

    def log_message(self, fmt: str, *args) -> None:
        return

    def do_GET(self) -> None:
        path = _path(self.path)
        if path == "/health":
            self._send(200, {"ok": True})
            return
        if not self._authorized():
            self._send(401, {"error": "令牌不对"})
            return
        if path == "/agents" or path == "/clients":
            self._send(200, {"agents": self.server.orchestrator.agents_view()})
            return
        if path == "/tasks":
            self._send(200, {"tasks": self.server.orchestrator.store.list_tasks()})
            return
        task_id, tail = _task_path(path)
        if task_id and tail == "":
            self._send_task(task_id)
            return
        if task_id and tail == "events":
            self._stream(task_id)
            return
        self._send(404, {"error": "没有这个地址"})

    def do_POST(self) -> None:
        if not self._authorized():
            self._send(401, {"error": "令牌不对"})
            return
        path = _path(self.path)
        try:
            body = self._body()
        except ValueError as exc:
            self._send(400, {"error": str(exc)})
            return
        try:
            if path == "/tasks":
                task = _task_from_body(body, self.server.orchestrator.config.timeout_s)
                view = self.server.orchestrator.submit(task, background=True)
                self._send(202, {"task": view})
                return
            if path == "/router-key":
                self.server.orchestrator.set_router_key(str(body.get("api_key") or ""))
                self._send(200, {"ok": True})
                return
            if path == "/router-test":
                self._send(200, self.server.orchestrator.test_router())
                return
            task_id, tail = _task_path(path)
            if task_id and tail == "cancel":
                self._send(200, {"task": self.server.orchestrator.cancel(task_id)})
                return
            if task_id and tail == "feedback":
                run_id = str(body.get("run_id") or "")
                vote = str(body.get("vote") or "")
                if not run_id:
                    self._send(400, {"error": "缺少 run_id"})
                    return
                self._send(200, {"task": self.server.orchestrator.feedback(task_id, run_id, vote)})
                return
        except OrchestratorError as exc:
            self._send(exc.status, {"error": exc.message})
            return
        except KeyError:
            self._send(404, {"error": "找不到这个任务"})
            return
        except Exception as exc:
            self._send(500, {"error": f"内部错误：{exc}"})
            return
        self._send(404, {"error": "没有这个地址"})

    def _send_task(self, task_id: str) -> None:
        try:
            self._send(200, {"task": self.server.orchestrator.store.task_view(task_id)})
        except KeyError:
            self._send(404, {"error": "找不到这个任务"})

    def _stream(self, task_id: str) -> None:
        try:
            self.server.orchestrator.store.task_row(task_id)
        except Exception:
            self._send(404, {"error": "找不到这个任务"})
            return
        if self.server.orchestrator.store.task_row(task_id) is None:
            self._send(404, {"error": "找不到这个任务"})
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        hub = self.server.orchestrator.hub
        subscribed = hub.subscribe(task_id)
        try:
            seen: set[int] = set()
            for event in self.server.orchestrator.store.list_events(task_id):
                seen.add(int(event["id"]))
                self._write_event(event)
                if event["kind"] in {"task_finished", "adopted"}:
                    return
            while True:
                try:
                    event = subscribed.get(timeout=15)
                except queue.Empty:
                    self.wfile.write(b": keepalive\n\n")
                    self.wfile.flush()
                    continue
                if event is None:
                    return
                event_id = event.get("id")
                if event_id in seen:
                    continue
                if event_id is not None:
                    seen.add(int(event_id))
                self._write_event(event)
                if event.get("kind") in {"task_finished", "adopted"}:
                    return
        except (BrokenPipeError, ConnectionResetError):
            return
        finally:
            hub.unsubscribe(task_id, subscribed)

    def _write_event(self, event: dict) -> None:
        payload = json.dumps(event, ensure_ascii=False).encode("utf-8")
        self.wfile.write(b"data: " + payload + b"\n\n")
        self.wfile.flush()

    def _authorized(self) -> bool:
        provided = self.headers.get("X-Orch-Token", "")
        return hmac.compare_digest(provided, self.server.token)

    def _body(self) -> dict:
        length = int(self.headers.get("Content-Length", "0") or "0")
        if length > _MAX_BODY:
            raise ValueError("请求太大")
        raw = self.rfile.read(length) if length else b""
        if not raw:
            return {}
        try:
            data = json.loads(raw.decode("utf-8"))
        except json.JSONDecodeError as exc:
            raise ValueError("请求不是 JSON") from exc
        if not isinstance(data, dict):
            raise ValueError("请求必须是 JSON 对象")
        return data

    def _send(self, status: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)


def ensure_token(path: Path) -> str:
    from_env = os.environ.get("AI_STAGE_ORCH_TOKEN", "").strip()
    if from_env:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(from_env + "\n", encoding="utf-8")
        os.chmod(path, 0o600)
        return from_env
    if path.is_file():
        existing = path.read_text(encoding="utf-8").strip()
        if existing:
            return existing
    token = secrets.token_urlsafe(24)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(token + "\n", encoding="utf-8")
    os.chmod(path, 0o600)
    return token


def serve(orchestrator: Orchestrator, host: str | None = None, port: int | None = None) -> OrchestratorHTTPServer:
    bind_host = host or orchestrator.config.server_host
    if bind_host == "localhost":
        bind_host = "127.0.0.1"
    if bind_host not in _LOOPBACK:
        raise OrchestratorError("调度服务只能监听本机回环地址")
    bind_port = orchestrator.config.server_port if port is None else port
    token = ensure_token(orchestrator.config.support_dir / "orchestrator.token")
    httpd = OrchestratorHTTPServer((bind_host, bind_port), orchestrator, token)
    actual_port = int(httpd.server_address[1])
    info = {"host": bind_host, "port": actual_port}
    orchestrator.config.support_dir.mkdir(parents=True, exist_ok=True)
    (orchestrator.config.support_dir / "orchestrator-server.json").write_text(
        json.dumps(info),
        encoding="utf-8",
    )
    return httpd


def _path(raw: str) -> str:
    path = urlparse(raw).path
    if path != "/":
        path = path.rstrip("/")
    return path or "/"


def _task_path(path: str) -> tuple[str | None, str]:
    parts = [part for part in path.split("/") if part]
    if len(parts) == 2 and parts[0] == "tasks":
        return parts[1], ""
    if len(parts) == 3 and parts[0] == "tasks":
        return parts[1], parts[2]
    return None, ""


def _task_from_body(body: dict, default_timeout: float) -> Task:
    prompt = str(body.get("prompt") or "").strip()
    project = str(body.get("project") or body.get("repo") or "").strip()
    if not prompt:
        raise OrchestratorError("需要填写任务")
    strategy = str(body.get("strategy") or "auto")
    if strategy not in {"auto", "single", "race", "pipeline"}:
        raise OrchestratorError("策略只能是 auto、single、race 或 pipeline")
    return Task(
        prompt=prompt,
        project=project,
        timeout_s=float(body.get("timeout_s") or default_timeout),
        strategy=strategy,
        agent=(str(body["agent"]) if body.get("agent") else None),
    )


def serve_forever(httpd: OrchestratorHTTPServer) -> None:
    thread = threading.Thread(target=httpd.serve_forever, name="orch-http", daemon=True)
    thread.start()
