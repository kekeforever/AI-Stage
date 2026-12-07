from __future__ import annotations

import glob
import os


def resolve_binary(candidates: list[str]) -> str | None:
    """Return the first existing file. Globs pick the newest match so versioned app paths work."""

    for raw in candidates:
        expanded = os.path.expanduser(raw)
        if any(char in expanded for char in "*?["):
            matches = [match for match in glob.glob(expanded) if os.path.isfile(match)]
            matches.sort(key=lambda match: os.path.getmtime(match), reverse=True)
            if matches:
                return matches[0]
            continue
        if os.path.isfile(expanded):
            return expanded
    return None
