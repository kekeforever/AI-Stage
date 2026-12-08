from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from orch import __version__
from orch.config import load_config
from orch.models import Task
from orch.runner import Orchestrator, OrchestratorError
from orch.server import serve
from orch.workers.gui import gui_dry_run


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="orch", description="AI Stage 图形界面调度")
    parser.add_argument("--version", action="version", version=f"orch {__version__}")
    sub = parser.add_subparsers(dest="cmd", required=True)

    run = sub.add_parser("run", help="把一条任务派到桌面客户端")
    _add_common(run)
    run.add_argument("prompt", help="任务内容")
    run.add_argument("--project", default="", help="可选的项目目录，会写进提示，并交给支持工作区的客户端")
    run.add_argument("--strategy", default="auto", choices=["auto", "single", "race", "pipeline"])
    run.add_argument("--agent", default=None, help="单个策略时指定客户端，例如 antigravity")
    run.add_argument("--timeout", type=float, default=None)
    run.add_argument("--decide-only", action="store_true", help="只输出路由决定，不真正发送")
    run.add_argument("--json", action="store_true")

    serve_parser = sub.add_parser("serve", help="启动本机 HTTP + SSE，给 AI Stage 用")
    _add_common(serve_parser)
    serve_parser.add_argument("--host", default=None)
    serve_parser.add_argument("--port", type=int, default=None)

    agents = sub.add_parser("agents", help="查看哪个桌面客户端现在能用")
    _add_common(agents)
    agents.add_argument("--json", action="store_true")

    dry = sub.add_parser("gui-dryrun", help="让 AI Stage 定位输入框，不发送")
    _add_common(dry)
    dry.add_argument("agent", help="客户端 id，例如 antigravity")

    args = parser.parse_args(argv)
    try:
        config = load_config(
            Path(args.config).expanduser() if args.config else None,
            support=Path(args.support_dir).expanduser() if args.support_dir else None,
        )
        if args.cmd == "serve":
            return _serve(config, args.host, args.port)
        if args.cmd == "gui-dryrun":
            return _gui_dry_run(config, args.agent)
        orchestrator = Orchestrator.from_config(config)
        if args.cmd == "agents":
            return _print_agents(orchestrator, args.json)
        return _run(orchestrator, args)
    except OrchestratorError as exc:
        print(exc.message, file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        print("已取消", file=sys.stderr)
        return 130


def _add_common(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--config", default=None)
    parser.add_argument("--support-dir", default=None)


def _run(orchestrator: Orchestrator, args) -> int:
    task = Task(
        prompt=args.prompt,
        project=args.project,
        timeout_s=args.timeout or orchestrator.config.timeout_s,
        strategy=args.strategy,
        agent=args.agent,
    )
    view = orchestrator.decide_only(task) if args.decide_only else orchestrator.submit(task, background=False)
    if args.json:
        print(json.dumps(view, ensure_ascii=False, indent=2))
    else:
        print(view.get("explanation") or view.get("error") or view.get("status"))
        for run in view.get("runs") or []:
            print(f"- {run.get('display_name')}: {run.get('summary') or run.get('error') or run.get('status')}")
    if view.get("status") in {"finished", "decided"}:
        return 0
    return 1


def _serve(config, host, port) -> int:
    orchestrator = Orchestrator.from_config(config)
    httpd = serve(orchestrator, host=host, port=port)
    bound = httpd.server_address
    print(f"调度服务已在 http://{bound[0]}:{bound[1]} 监听")
    print(f"令牌文件：{config.support_dir / 'orchestrator.token'}")
    print("只接受本机连接。按 Ctrl+C 停止。")
    try:
        httpd.serve_forever()
    finally:
        httpd.server_close()
    return 0


def _gui_dry_run(config, agent: str) -> int:
    snap = gui_dry_run(config, agent)
    message = snap.get("progress") or snap.get("summary") or snap.get("error") or snap.get("state")
    print(message)
    return 0 if snap.get("state") == "finished" else 1


def _print_agents(orchestrator: Orchestrator, as_json: bool) -> int:
    agents = orchestrator.agents_view()
    if as_json:
        print(json.dumps(agents, ensure_ascii=False, indent=2))
        return 0
    for agent in agents:
        print(f"{agent['display_name']}: {agent['status']} {agent.get('reason') or ''}")
    return 0
