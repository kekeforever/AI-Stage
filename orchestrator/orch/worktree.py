from __future__ import annotations

import subprocess
import threading
from dataclasses import dataclass
from pathlib import Path


class WorktreeError(Exception):
    def __init__(self, message: str):
        super().__init__(message)
        self.message = message


@dataclass
class Worktree:
    path: Path
    branch: str
    base_sha: str
    agent: str


@dataclass
class CollectedDiff:
    files: int
    insertions: int
    deletions: int
    preview: str
    patch: str

    def as_stats(self) -> dict[str, int]:
        return {"files": self.files, "insertions": self.insertions, "deletions": self.deletions}


@dataclass
class AdoptOutcome:
    ok: bool
    message: str


class WorktreeManager:
    """One git worktree per agent run, branched from a pinned base commit."""

    def __init__(self) -> None:
        self._guard = threading.Lock()
        self._locks: dict[str, threading.Lock] = {}

    def create(self, repo: Path, task_id: str, agent: str, base_ref: str = "HEAD") -> Worktree:
        repo = repo.expanduser().resolve()
        self._ensure_repo(repo)
        if not _safe_segment(task_id) or not _safe_segment(agent):
            raise WorktreeError("任务或智能体名称含有不能用于分支的字符")
        with self._repo_lock(repo):
            self._ensure_excluded(repo)
            base_sha = self._git(repo, "rev-parse", "--verify", base_ref).strip()
            branch = f"orch/{task_id}/{agent}"
            path = repo / ".orchestrator" / "wt" / f"{task_id}-{agent}"
            if path.exists():
                raise WorktreeError(f"隔离目录已存在：{path}")
            path.parent.mkdir(parents=True, exist_ok=True)
            self._git(repo, "worktree", "add", "-b", branch, str(path), base_sha)
        return Worktree(path=path, branch=branch, base_sha=base_sha, agent=agent)

    def collect(self, worktree: Worktree) -> CollectedDiff:
        with self._repo_lock(worktree.path):
            self._git(worktree.path, "add", "-A")
            numstat = self._git(
                worktree.path,
                "diff",
                "--cached",
                "--numstat",
                worktree.base_sha,
            )
            preview = self._git(
                worktree.path,
                "diff",
                "--cached",
                "--no-color",
                "--no-ext-diff",
                worktree.base_sha,
            )
        files, insertions, deletions = _parse_numstat(numstat)
        if len(preview) > 200_000:
            preview = preview[:200_000] + "\n... [diff truncated]\n"
        return CollectedDiff(
            files=files,
            insertions=insertions,
            deletions=deletions,
            preview=preview,
            patch=preview,
        )

    def adopt(self, repo: Path, worktree: Worktree) -> AdoptOutcome:
        repo = repo.expanduser().resolve()
        with self._repo_lock(repo):
            if not worktree.path.is_dir():
                return AdoptOutcome(False, "隔离目录已经不在了")
            dirty = self._tracked_changes(repo)
            if dirty:
                return AdoptOutcome(False, "主工作区有未提交的改动，先提交或暂存后再采纳")
            self._git(worktree.path, "add", "-A")
            staged = subprocess.run(
                ["git", "-C", str(worktree.path), "diff", "--cached", "--quiet"],
                check=False,
            )
            if staged.returncode != 0:
                message = f"orch: {worktree.agent}\n\n由调度器提交，便于采纳后追溯。"
                commit = subprocess.run(
                    [
                        "git",
                        "-C",
                        str(worktree.path),
                        "-c",
                        "user.name=AI Stage Orchestrator",
                        "-c",
                        "user.email=orchestrator@ai-stage.local",
                        "commit",
                        "-m",
                        message,
                    ],
                    capture_output=True,
                    text=True,
                )
                if commit.returncode != 0:
                    detail = (commit.stderr or commit.stdout or "提交失败").strip()
                    return AdoptOutcome(False, detail)
            same = subprocess.run(
                ["git", "-C", str(worktree.path), "diff", "--quiet", worktree.base_sha, "HEAD"],
                check=False,
            )
            if same.returncode == 0:
                return AdoptOutcome(False, "没有可采纳的改动")
            merge = subprocess.run(
                [
                    "git",
                    "-C",
                    str(repo),
                    "-c",
                    "user.name=AI Stage Orchestrator",
                    "-c",
                    "user.email=orchestrator@ai-stage.local",
                    "merge",
                    "--no-ff",
                    "--no-edit",
                    worktree.branch,
                ],
                capture_output=True,
                text=True,
            )
            if merge.returncode != 0:
                subprocess.run(["git", "-C", str(repo), "merge", "--abort"], check=False)
                detail = (merge.stderr or merge.stdout or "合并失败").strip()
                return AdoptOutcome(False, detail)
        return AdoptOutcome(True, f"已合并 {worktree.branch}")

    def remove(self, repo: Path, worktree: Worktree) -> None:
        repo = repo.expanduser().resolve()
        with self._repo_lock(repo):
            self._remove_unlocked(repo, worktree.path, worktree.branch)

    def sweep(self, repo: Path, keep_paths: set[str], keep_branches: set[str]) -> list[str]:
        """Delete orchestrator worktrees and orch/* branches that are not waiting to be adopted."""

        repo = repo.expanduser().resolve()
        if not self._is_work_tree(repo):
            return []
        removed: list[str] = []
        with self._repo_lock(repo):
            root = (repo / ".orchestrator" / "wt").resolve()
            for path, branch in self._orchestrator_worktrees(repo, root):
                if str(path) in keep_paths:
                    continue
                self._remove_unlocked(repo, path, branch if branch not in keep_branches else "")
                removed.append(str(path))
                if branch and branch not in keep_branches:
                    removed.append(branch)
            for branch in self._orch_branches(repo):
                if branch in keep_branches:
                    continue
                subprocess.run(
                    ["git", "-C", str(repo), "branch", "-D", branch],
                    check=False,
                    capture_output=True,
                    text=True,
                )
                removed.append(branch)
        return removed

    def _remove_unlocked(self, repo: Path, path: Path, branch: str) -> None:
        subprocess.run(
            ["git", "-C", str(repo), "worktree", "remove", "--force", str(path)],
            check=False,
            capture_output=True,
            text=True,
        )
        subprocess.run(
            ["git", "-C", str(repo), "worktree", "prune"],
            check=False,
            capture_output=True,
            text=True,
        )
        if branch:
            subprocess.run(
                ["git", "-C", str(repo), "branch", "-D", branch],
                check=False,
                capture_output=True,
                text=True,
            )

    def _is_work_tree(self, repo: Path) -> bool:
        probe = subprocess.run(
            ["git", "-C", str(repo), "rev-parse", "--is-inside-work-tree"],
            capture_output=True,
            text=True,
        )
        return probe.returncode == 0 and probe.stdout.strip() == "true"

    def _orchestrator_worktrees(self, repo: Path, root: Path) -> list[tuple[Path, str]]:
        listing = subprocess.run(
            ["git", "-C", str(repo), "worktree", "list", "--porcelain"],
            capture_output=True,
            text=True,
        )
        found: list[tuple[Path, str]] = []
        current: Path | None = None
        branch = ""

        def remember() -> None:
            if current is None:
                return
            resolved = current.resolve() if current.exists() else current
            try:
                resolved.relative_to(root)
            except ValueError:
                return
            found.append((resolved, branch))

        for line in listing.stdout.splitlines():
            if line.startswith("worktree "):
                remember()
                current = Path(line.split(" ", 1)[1])
                branch = ""
            elif line.startswith("branch "):
                branch = line.split(" ", 1)[1].removeprefix("refs/heads/")
        remember()
        return found

    def _orch_branches(self, repo: Path) -> list[str]:
        listing = subprocess.run(
            ["git", "-C", str(repo), "for-each-ref", "--format=%(refname:short)", "refs/heads"],
            capture_output=True,
            text=True,
        )
        return [line.strip() for line in listing.stdout.splitlines() if line.strip().startswith("orch/")]

    def _tracked_changes(self, repo: Path) -> bool:
        unstaged = subprocess.run(["git", "-C", str(repo), "diff", "--quiet"], check=False)
        staged = subprocess.run(["git", "-C", str(repo), "diff", "--cached", "--quiet"], check=False)
        return unstaged.returncode != 0 or staged.returncode != 0

    def _ensure_repo(self, repo: Path) -> None:
        probe = subprocess.run(
            ["git", "-C", str(repo), "rev-parse", "--is-inside-work-tree"],
            capture_output=True,
            text=True,
        )
        if probe.returncode != 0 or probe.stdout.strip() != "true":
            raise WorktreeError(f"不是 git 工作区：{repo}")

    def _ensure_excluded(self, repo: Path) -> None:
        git_dir = Path(self._git(repo, "rev-parse", "--absolute-git-dir").strip())
        exclude = git_dir / "info" / "exclude"
        exclude.parent.mkdir(parents=True, exist_ok=True)
        existing = exclude.read_text(encoding="utf-8") if exclude.exists() else ""
        if ".orchestrator/" in existing:
            return
        with exclude.open("a", encoding="utf-8") as handle:
            if existing and not existing.endswith("\n"):
                handle.write("\n")
            handle.write(".orchestrator/\n")

    def _repo_lock(self, repo: Path) -> threading.Lock:
        try:
            key = str(repo.expanduser().resolve())
        except OSError:
            key = str(repo)
        with self._guard:
            lock = self._locks.get(key)
            if lock is None:
                lock = threading.Lock()
                self._locks[key] = lock
            return lock

    @staticmethod
    def _git(repo: Path, *args: str) -> str:
        completed = subprocess.run(
            ["git", "-C", str(repo), *args],
            capture_output=True,
            text=True,
        )
        if completed.returncode != 0:
            detail = (completed.stderr or completed.stdout or "git 失败").strip()
            raise WorktreeError(detail)
        return completed.stdout


def _safe_segment(value: str) -> bool:
    if not value or len(value) > 80:
        return False
    return all(ch.isalnum() or ch in {"-", "_"} for ch in value)


def _parse_numstat(text: str) -> tuple[int, int, int]:
    files = 0
    insertions = 0
    deletions = 0
    for line in text.splitlines():
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        files += 1
        if parts[0].strip() != "-":
            insertions += int(parts[0])
        if parts[1].strip() != "-":
            deletions += int(parts[1])
    return files, insertions, deletions
