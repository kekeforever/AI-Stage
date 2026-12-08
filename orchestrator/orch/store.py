from __future__ import annotations

import json
import sqlite3
import threading
import time
from pathlib import Path
from typing import Any

from orch.models import Task


def now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


class Store:
    """SQLite history for tasks, runs, the bandit, and quota cooldowns."""

    def __init__(self, path: Path):
        path.parent.mkdir(parents=True, exist_ok=True)
        self.path = path
        self._lock = threading.Lock()
        self._conn = sqlite3.connect(path, check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._conn.execute("PRAGMA journal_mode=WAL")
        self._migrate()

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    def _migrate(self) -> None:
        self._conn.executescript(
            """
            CREATE TABLE IF NOT EXISTS tasks (
                id TEXT PRIMARY KEY,
                prompt TEXT NOT NULL,
                repo TEXT NOT NULL,
                base_ref TEXT NOT NULL,
                test_cmd TEXT,
                timeout_s REAL NOT NULL,
                strategy TEXT NOT NULL,
                mode TEXT NOT NULL,
                agent TEXT,
                attachments_json TEXT NOT NULL,
                status TEXT NOT NULL,
                error TEXT,
                decision_json TEXT,
                winner_run_id TEXT,
                adopted_run_id TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS runs (
                id TEXT PRIMARY KEY,
                task_id TEXT NOT NULL,
                agent TEXT NOT NULL,
                display_name TEXT NOT NULL,
                role TEXT NOT NULL,
                status TEXT NOT NULL,
                progress TEXT,
                summary TEXT,
                error TEXT,
                worktree TEXT,
                branch TEXT,
                base_sha TEXT,
                diff_stats_json TEXT,
                diff_preview TEXT,
                tests_json TEXT,
                usage_json TEXT,
                log_path TEXT,
                route_score REAL,
                adoptable INTEGER NOT NULL DEFAULT 0,
                started_at TEXT NOT NULL,
                finished_at TEXT
            );
            CREATE TABLE IF NOT EXISTS events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                task_id TEXT NOT NULL,
                run_id TEXT,
                kind TEXT NOT NULL,
                message TEXT NOT NULL,
                created_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS bandit_arms (
                agent TEXT NOT NULL,
                task_type TEXT NOT NULL,
                alpha REAL NOT NULL,
                beta REAL NOT NULL,
                PRIMARY KEY (agent, task_type)
            );
            CREATE TABLE IF NOT EXISTS cooldowns (
                agent TEXT PRIMARY KEY,
                until_epoch REAL NOT NULL,
                reason TEXT NOT NULL
            );
            """
        )
        self._conn.commit()

    def create_task(self, task: Task) -> None:
        stamp = now_iso()
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO tasks (
                    id, prompt, repo, base_ref, test_cmd, timeout_s, strategy, mode, agent,
                    attachments_json, status, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'queued', ?, ?)
                """,
                (
                    task.id,
                    task.prompt,
                    task.project,
                    task.base_ref,
                    task.test_cmd,
                    task.timeout_s,
                    task.strategy,
                    task.mode,
                    task.agent,
                    json.dumps(task.attachments),
                    stamp,
                    stamp,
                ),
            )
            self._conn.commit()

    def save_decision(self, task_id: str, decision: dict[str, Any], status: str | None = None) -> None:
        with self._lock:
            if status is None:
                self._conn.execute(
                    "UPDATE tasks SET decision_json = ?, updated_at = ? WHERE id = ?",
                    (json.dumps(decision, ensure_ascii=False), now_iso(), task_id),
                )
            else:
                self._conn.execute(
                    "UPDATE tasks SET decision_json = ?, status = ?, updated_at = ? WHERE id = ?",
                    (json.dumps(decision, ensure_ascii=False), status, now_iso(), task_id),
                )
            self._conn.commit()

    def set_task_status(self, task_id: str, status: str, error: str | None = None, winner: str | None = None) -> None:
        with self._lock:
            self._conn.execute(
                """
                UPDATE tasks
                SET status = ?, error = COALESCE(?, error), winner_run_id = COALESCE(?, winner_run_id), updated_at = ?
                WHERE id = ?
                """,
                (status, error, winner, now_iso(), task_id),
            )
            self._conn.commit()

    def mark_adopted(self, task_id: str, run_id: str) -> None:
        with self._lock:
            self._conn.execute(
                "UPDATE tasks SET status = 'adopted', adopted_run_id = ?, updated_at = ? WHERE id = ?",
                (run_id, now_iso(), task_id),
            )
            self._conn.commit()

    def create_run(self, row: dict[str, Any]) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO runs (
                    id, task_id, agent, display_name, role, status, progress, summary, error,
                    worktree, branch, base_sha, diff_stats_json, diff_preview, tests_json,
                    usage_json, log_path, route_score, adoptable, started_at, finished_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    row["id"],
                    row["task_id"],
                    row["agent"],
                    row.get("display_name") or row["agent"],
                    row.get("role") or "single",
                    row.get("status") or "running",
                    row.get("progress"),
                    row.get("summary"),
                    row.get("error"),
                    row.get("worktree"),
                    row.get("branch"),
                    row.get("base_sha"),
                    json.dumps(row.get("diff_stats") or {}),
                    row.get("diff_preview"),
                    json.dumps(row.get("tests") or {}),
                    json.dumps(row.get("usage") or {}),
                    row.get("log_path"),
                    row.get("route_score"),
                    1 if row.get("adoptable") else 0,
                    row.get("started_at") or now_iso(),
                    row.get("finished_at"),
                ),
            )
            self._conn.commit()

    def update_run(self, run_id: str, **fields: Any) -> None:
        columns: dict[str, Any] = {}
        for key, value in fields.items():
            if key == "diff_stats":
                columns["diff_stats_json"] = json.dumps(value)
            elif key == "tests":
                columns["tests_json"] = json.dumps(value)
            elif key == "usage":
                columns["usage_json"] = json.dumps(value)
            elif key == "adoptable":
                columns["adoptable"] = 1 if value else 0
            else:
                columns[key] = value
        if not columns:
            return
        assignments = ", ".join(f"{name} = ?" for name in columns)
        with self._lock:
            self._conn.execute(
                f"UPDATE runs SET {assignments} WHERE id = ?",
                (*columns.values(), run_id),
            )
            self._conn.commit()

    def add_event(self, task_id: str, kind: str, message: str, run_id: str | None = None) -> dict[str, Any]:
        stamp = now_iso()
        with self._lock:
            cursor = self._conn.execute(
                "INSERT INTO events (task_id, run_id, kind, message, created_at) VALUES (?, ?, ?, ?, ?)",
                (task_id, run_id, kind, message, stamp),
            )
            self._conn.commit()
            event_id = int(cursor.lastrowid)
        return {
            "id": event_id,
            "task_id": task_id,
            "run_id": run_id,
            "kind": kind,
            "message": message,
            "created_at": stamp,
        }

    def list_events(self, task_id: str) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM events WHERE task_id = ? ORDER BY id",
                (task_id,),
            ).fetchall()
        return [dict(row) for row in rows]

    def list_tasks(self, limit: int = 30) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT id FROM tasks ORDER BY created_at DESC LIMIT ?",
                (limit,),
            ).fetchall()
        return [self.task_view(row["id"]) for row in rows]

    def task_row(self, task_id: str) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute("SELECT * FROM tasks WHERE id = ?", (task_id,)).fetchone()
        return dict(row) if row else None

    def runs_for(self, task_id: str) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM runs WHERE task_id = ? ORDER BY started_at, id",
                (task_id,),
            ).fetchall()
        return [self._run_view(row) for row in rows]

    def run_row(self, run_id: str) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute("SELECT * FROM runs WHERE id = ?", (run_id,)).fetchone()
        if row is None:
            return None
        return self._run_view(row)

    def task_view(self, task_id: str) -> dict[str, Any]:
        row = self.task_row(task_id)
        if row is None:
            raise KeyError(task_id)
        decision = json.loads(row["decision_json"]) if row.get("decision_json") else {}
        return {
            "id": row["id"],
            "prompt": row["prompt"],
            "repo": row["repo"],
            "project": row["repo"],
            "base_ref": row["base_ref"],
            "test_cmd": row["test_cmd"],
            "status": row["status"],
            "error": row["error"],
            "strategy": decision.get("strategy"),
            "explanation": decision.get("explanation") or "",
            "tags": decision.get("tags") or {},
            "chosen": decision.get("chosen") or [],
            "fallback": decision.get("fallback") or [],
            "skipped": decision.get("skipped") or [],
            "ranked": decision.get("ranked") or [],
            "roles": decision.get("roles"),
            "winner_run_id": row["winner_run_id"],
            "adopted_run_id": row["adopted_run_id"],
            "created_at": row["created_at"],
            "updated_at": row["updated_at"],
            "runs": self.runs_for(task_id),
        }

    @staticmethod
    def _run_view(row: sqlite3.Row) -> dict[str, Any]:
        data = dict(row)
        tests = json.loads(data.pop("tests_json") or "{}")
        stats = json.loads(data.pop("diff_stats_json") or "{}")
        usage = json.loads(data.pop("usage_json") or "{}")
        data["tests"] = tests
        data["diff_stats"] = stats
        data["usage"] = usage
        data["adoptable"] = bool(data.get("adoptable"))
        return data

    def arm(self, agent: str, task_type: str) -> tuple[float, float]:
        with self._lock:
            row = self._conn.execute(
                "SELECT alpha, beta FROM bandit_arms WHERE agent = ? AND task_type = ?",
                (agent, task_type),
            ).fetchone()
        if row is None:
            return 1.0, 1.0
        return float(row["alpha"]), float(row["beta"])

    def bump_arm(self, agent: str, task_type: str, success: bool) -> tuple[float, float]:
        with self._lock:
            row = self._conn.execute(
                "SELECT alpha, beta FROM bandit_arms WHERE agent = ? AND task_type = ?",
                (agent, task_type),
            ).fetchone()
            alpha = float(row["alpha"]) if row else 1.0
            beta = float(row["beta"]) if row else 1.0
            if success:
                alpha += 1.0
            else:
                beta += 1.0
            self._conn.execute(
                """
                INSERT INTO bandit_arms (agent, task_type, alpha, beta) VALUES (?, ?, ?, ?)
                ON CONFLICT(agent, task_type) DO UPDATE SET alpha = excluded.alpha, beta = excluded.beta
                """,
                (agent, task_type, alpha, beta),
            )
            self._conn.commit()
        return alpha, beta

    def set_cooldown(self, agent: str, until_epoch: float, reason: str) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO cooldowns (agent, until_epoch, reason) VALUES (?, ?, ?)
                ON CONFLICT(agent) DO UPDATE SET until_epoch = excluded.until_epoch, reason = excluded.reason
                """,
                (agent, until_epoch, reason),
            )
            self._conn.commit()

    def all_runs(self) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute("SELECT * FROM runs").fetchall()
        return [self._run_view(row) for row in rows]

    def cooldown_until(self, agent: str) -> float:
        with self._lock:
            row = self._conn.execute(
                "SELECT until_epoch FROM cooldowns WHERE agent = ?",
                (agent,),
            ).fetchone()
        if row is None:
            return 0.0
        return float(row["until_epoch"])
