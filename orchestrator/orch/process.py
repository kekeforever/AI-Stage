from __future__ import annotations

import os
import subprocess
import threading
import time
from dataclasses import dataclass

from orch.redact import redact


@dataclass
class ProcessResult:
    exit_code: int | None
    timed_out: bool
    cancelled: bool
    stdout: str
    stderr: str
    duration_ms: int

    @property
    def combined(self) -> str:
        parts = [self.stdout]
        if self.stderr:
            parts.append(self.stderr)
        return redact("\n".join(part for part in parts if part))


class ProcessTracker:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._procs: list[subprocess.Popen[str]] = []

    def add(self, proc: subprocess.Popen[str]) -> None:
        with self._lock:
            self._procs.append(proc)

    def kill_all(self) -> None:
        with self._lock:
            procs = list(self._procs)
        for proc in procs:
            _kill(proc)


def run_logged(
    argv: list[str],
    cwd: str | os.PathLike[str],
    timeout: float,
    cancel: threading.Event | None = None,
    tracker: ProcessTracker | None = None,
    env: dict[str, str] | None = None,
    on_line=None,
    stdin_text: str | None = None,
) -> ProcessResult:
    started = time.monotonic()
    merged = os.environ.copy()
    merged["BROWSER"] = "true"
    merged["CI"] = "1"
    if env:
        merged.update(env)
    proc = subprocess.Popen(
        argv,
        cwd=str(cwd),
        stdin=subprocess.PIPE if stdin_text is not None else subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        start_new_session=True,
        env=merged,
    )
    if tracker is not None:
        tracker.add(proc)
    if stdin_text is not None and proc.stdin is not None:
        try:
            proc.stdin.write(stdin_text)
            proc.stdin.close()
        except OSError:
            pass

    stdout_chunks: list[str] = []
    stderr_chunks: list[str] = []

    def _read_stdout() -> None:
        assert proc.stdout is not None
        for line in proc.stdout:
            stdout_chunks.append(line)
            if on_line is not None:
                on_line(line.rstrip("\n"))

    def _read_stderr() -> None:
        assert proc.stderr is not None
        stderr_chunks.extend(proc.stderr)

    out_thread = threading.Thread(target=_read_stdout, daemon=True)
    err_thread = threading.Thread(target=_read_stderr, daemon=True)
    out_thread.start()
    err_thread.start()

    timed_out = False
    cancelled = False
    deadline = started + max(0.1, timeout)
    while proc.poll() is None:
        if cancel is not None and cancel.is_set():
            cancelled = True
            _kill(proc)
            break
        if time.monotonic() >= deadline:
            timed_out = True
            _kill(proc)
            break
        time.sleep(0.05)
    if cancel is not None and cancel.is_set():
        cancelled = True
        timed_out = False
    out_thread.join(timeout=2)
    err_thread.join(timeout=2)
    code = proc.poll()
    duration_ms = int((time.monotonic() - started) * 1000)
    return ProcessResult(
        exit_code=code,
        timed_out=timed_out,
        cancelled=cancelled,
        stdout=_cap("".join(stdout_chunks)),
        stderr=_cap("".join(stderr_chunks)),
        duration_ms=duration_ms,
    )


def run_capture(argv: list[str], timeout: float = 12) -> ProcessResult:
    return run_logged(argv, cwd=os.getcwd(), timeout=timeout)


def _kill(proc: subprocess.Popen[str]) -> None:
    if proc.poll() is not None:
        return
    try:
        os.killpg(proc.pid, 15)
    except (ProcessLookupError, PermissionError, OSError):
        proc.kill()
    try:
        proc.wait(timeout=2)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, 9)
        except (ProcessLookupError, PermissionError, OSError):
            proc.kill()
        proc.wait(timeout=2)


def _cap(text: str, limit: int = 200_000) -> str:
    if len(text) <= limit:
        return text
    return text[:limit] + "\n... [truncated]\n"
