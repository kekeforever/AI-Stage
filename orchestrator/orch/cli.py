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
    parser = argparse.ArgumentParser(prog="orch", description="AI Stage 多智能体调度")
    parser.add_argument("--version", action="version", version=f"orch {__version__}")
    sub = parser.add_subparsers(dest="cmd", required=True)

    run = sub.add_parser("run", help="把一条任务派给合适的智能体")
    _add_common(run)
    run.add_argument("prompt", help="任务内容")
    run.add_argument("--repo", required=True, help="目标 git 仓库")
    run.add_argument("--base", default="HEAD", help="隔离分支的起点，默认 HEAD")
    run.add_argument("--test", dest="test_cmd", default=None, help="结束后在隔离目录里跑的测试命令")
    run.add_argument("--strategy", default="auto", choices=["auto", "single", "race", "pipeline"])
    run.add_argument("--mode", default="auto", choices=["auto", "cli", "gui"])
    run.add_argument("--agent", default=None, help="指定智能体，例如 codex")
    run.add_argument("--timeout", type=float, default=None)
    run.add_argument("--decide-only", action="store_true", help="只输出路由决定，不真正执行")
    run.add_argument("--json", action="store_true")

    serve_parser = sub.add_parser("serve", help="启动本机 HTTP + SSE，给 AI Stage 用")
    _add_common(serve_parser)
    serve_parser.add_argument("--host", default=None)
    serve_parser.add_argument("--port", type=int, default=None)

    agents = sub.add_parser("agents", help="查看谁现在能用")
    _add_common(agents)
    agents.add_argument("--json", action="store_true")

    adopt = sub.add_parser("adopt", help="把某次运行的改动合并进当前分支")
    _add_common(adopt)
    adopt.add_argument("task_id")
    adopt.add_argument("run_id")

    gc = sub.add_parser("gc", help="清掉不再等待采纳的隔离目录和 orch 分支")
    _add_common(gc)
    gc.add_argument("--repo", default=None, help="同时查看这个仓库里历史没有记录的隔离目录")
    gc.add_argument("--dry-run", action="store_true", help="只预览，不删除（这是默认行为）")
    gc.add_argument("--yes", action="store_true", help="真正删除历史里确认可以丢弃的隔离目录")

    dry = sub.add_parser("gui-dryrun", help="让正在运行的 AI Stage 定位输入框，不发送")
    _add_common(dry)
    dry.add_argument("agent", choices=["antigravity", "minimax"])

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
        if args.cmd == "adopt":
            view = orchestrator.adopt(args.task_id, args.run_id)
            print(f"已采纳：任务 {args.task_id}，运行 {args.run_id}，状态 {view['status']}")
            return 0
        if args.cmd == "gc":
            return _gc(
                orchestrator,
                Path(args.repo).expanduser() if args.repo else None,
                apply=bool(args.yes),
            )
        return _run(orchestrator, args)
    except OrchestratorError as exc:
        print(exc.message, file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        print("已取消", file=sys.stderr)
        return 130


def _run(orchestrator: Orchestrator, args) -> int:
    task = Task(
        prompt=args.prompt,
        repo=args.repo,
        base_ref=args.base,
        test_cmd=args.test_cmd,
        timeout_s=args.timeout or orchestrator.config.timeout_s,
        strategy=args.strategy,
        mode=args.mode,
        agent=args.agent,
    )
    if args.decide_only:
        view = orchestrator.decide_only(task)
    else:
        view = orchestrator.submit(task, background=False)
    if args.json:
        print(json.dumps(view, ensure_ascii=False, indent=2))
    else:
        _print_task(view)
    if view["status"] in {"finished", "decided", "adopted"}:
        return 0
    return 1


def _serve(config, host, port) -> int:
    orchestrator = Orchestrator.from_config(config)
    httpd = serve(orchestrator, host=host, port=port)
    bound = httpd.server_address
    token_path = config.support_dir / "orchestrator.token"
    print(f"调度服务已在 http://{bound[0]}:{bound[1]} 监听")
    print(f"令牌文件：{token_path}")
    print("只接受本机连接。按 Ctrl+C 停止。")
    try:
        httpd.serve_forever()
    finally:
        httpd.server_close()
    return 0


def _gc(orchestrator: Orchestrator, repo: Path | None, apply: bool) -> int:
    report = orchestrator.gc(repo, apply=apply)
    if report["dry_run"]:
        print("预览，不会删除。确认请加 --yes。")
    targets = report["removed"] if apply else report["would_remove"]
    if targets:
        print("将删除：" if report["dry_run"] else "已删除：")
        for item in targets:
            print(f"- {item}")
    else:
        print("没有历史记录可以丢弃的隔离目录")
    if report["kept_unknown"]:
        print("以下目录或分支不在这份历史里，已保留：")
        for item in report["kept_unknown"]:
            print(f"- {item}")
    return 0


def _gui_dry_run(config, agent: str) -> int:
    snap = gui_dry_run(config, agent)
    message = snap.get("progress") or snap.get("summary") or snap.get("error") or snap.get("state")
    print(message)
    return 0 if snap.get("state") == "finished" else 1


def _print_agents(orchestrator: Orchestrator, as_json: bool) -> int:
    rows = orchestrator.agents_view()
    if as_json:
        print(json.dumps({"agents": rows}, ensure_ascii=False, indent=2))
        return 0
    for row in rows:
        mark = "可用" if row["available"] else "不可用"
        print(f"{row['display_name']:<22} {mark}  {row['reason']}")
    return 0


def _print_task(view: dict) -> None:
    print(view.get("explanation") or "")
    print(f"状态：{view['status']}")
    if view.get("error"):
        print(f"原因：{view['error']}")
    for run in view.get("runs") or []:
        stats = run.get("diff_stats") or {}
        tests = run.get("tests") or {}
        if tests.get("ran"):
            test_text = "测试通过" if tests.get("passed") else "测试未过"
        else:
            test_text = "未跑测试"
        print(
            f"- {run.get('display_name')} [{run.get('status')}] "
            f"+{stats.get('insertions', 0)}/-{stats.get('deletions', 0)} "
            f"{stats.get('files', 0)} 个文件，{test_text}"
        )
        if run.get("summary"):
            print(f"  {run['summary'][:400]}")


def _add_common(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--config", default=None, help="配置文件，默认用内置或支持目录里的 orchestrator.yaml")
    parser.add_argument("--support-dir", default=None, help="状态目录，默认是 AI Stage 的 Application Support")


if __name__ == "__main__":
    raise SystemExit(main())
