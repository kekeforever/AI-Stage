from __future__ import annotations


def judge(runs: list[dict]) -> str | None:
    """Pick a run to highlight. Tests passing outrank everything else."""

    if not runs:
        return None

    def bucket(run: dict) -> int:
        tests = run.get("tests") or {}
        stats = run.get("diff_stats") or {}
        has_diff = (stats.get("files") or 0) > 0 or (stats.get("insertions") or 0) > 0
        if tests.get("passed") is True:
            return 3
        if not tests.get("ran") and has_diff:
            return 2
        if has_diff:
            return 1
        return 0

    def key(run: dict) -> tuple:
        return (bucket(run), float(run.get("route_score") or 0), run.get("id") or "")

    return max(runs, key=key)["id"]
