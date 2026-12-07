"""Shared rule: a GUI send is allowed only inside an explicit workspace root."""

from __future__ import annotations

import os


def normalize_path(path: str) -> str:
    raw = (path or "").strip()
    if not raw:
        return ""
    expanded = os.path.expanduser(raw)
    if not os.path.isabs(expanded):
        return ""
    return os.path.normpath(expanded)


def workspace_allows(configured_root: str, job_workspace: str) -> bool:
    """True when the job directory is the configured root or a folder inside it.

    The filesystem root is never a valid target. A sibling whose name merely
    starts with the root (`/repo` vs `/repo-other`) is rejected.
    """

    root = normalize_path(configured_root)
    job = normalize_path(job_workspace)
    if root in {"", "/"} or job in {"", "/"}:
        return False
    if job == root:
        return True
    prefix = root if root.endswith(os.sep) else root + os.sep
    return job.startswith(prefix)
