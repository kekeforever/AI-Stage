from __future__ import annotations

import json
import re
from typing import Callable

from orch.models import Task, TaskTags

TASK_TYPES = {"bugfix", "feature", "refactor", "test", "docs", "review", "vision", "other"}
DIFFICULTIES = {"easy", "medium", "hard"}

_IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".heic", ".mp4", ".mov", ".webm"}

_RULES: list[tuple[str, tuple[str, ...]]] = [
    ("vision", ("读图", "看图", "截图", "截屏", "图片", "视频", "screenshot", "image", "vision")),
    ("test", ("单元测试", "写测试", "补测试", "unit test", "pytest", "测试用例")),
    ("review", ("代码审查", "review", "复查", "评审")),
    ("refactor", ("重构", "多文件", "长上下文", "refactor", "迁移")),
    ("docs", ("文档", "readme", "说明", "注释文档", "中文长文")),
    ("bugfix", ("修复", "修 bug", "bug", "报错", "fix", "崩溃")),
    ("feature", ("实现", "新增", "添加功能", "feature", "加一个")),
]

_HARD = ("重构", "架构", "多文件", "迁移", "复杂", "from scratch", "长上下文")
_EASY = ("简单", "注释", "typo", "小改", "一行", "拼写", "docstring")
_CHEAP = ("便宜", "省钱", "低成本", "预算", "cheap", "budget", "省额度")

_LANGUAGES = (
    ("swift", "swift"),
    ("python", "python"),
    ("typescript", "typescript"),
    ("golang", "go"),
    (" rust", "rust"),
    ("java", "java"),
)


class RulesClassifier:
    def classify(self, task: Task) -> TaskTags:
        text = f"{task.prompt}\n{' '.join(task.attachments)}".lower()
        task_type = "other"
        for name, words in _RULES:
            if any(word in text for word in words):
                task_type = name
                break
        needs_vision = task_type == "vision" or _has_image(task.attachments) or any(
            word in text for word in ("读图", "看图", "截图", "截屏", "screenshot", "图片")
        )
        if needs_vision and task_type == "other":
            task_type = "vision"
        if any(word in text for word in _HARD):
            difficulty = "hard"
        elif any(word in text for word in _EASY) or task_type == "test":
            difficulty = "easy"
        else:
            difficulty = "medium"
        return TaskTags(
            type=task_type,
            difficulty=difficulty,
            language=_language(text, task.attachments),
            needs_vision=needs_vision,
            cost_sensitive=any(word in text for word in _CHEAP),
        )


class LLMClassifier:
    """Optional second pass. `complete` returns model text, or None when no model is available."""

    def __init__(self, complete: Callable[[str], str | None]):
        self.complete = complete

    def classify(self, task: Task) -> TaskTags | None:
        prompt = (
            "把下面的编程任务分类，只回复一个 JSON 对象，不要解释。\n"
            '{"type":"bugfix|feature|refactor|test|docs|review|vision|other",'
            '"difficulty":"easy|medium|hard","language":"...",'
            '"needs_vision":false,"cost_sensitive":false}\n\n'
            f"{task.prompt}"
        )
        raw = self.complete(prompt)
        if not raw:
            return None
        return parse_tag_json(raw)


class HybridClassifier:
    def __init__(self, rules: RulesClassifier, llm: LLMClassifier | None = None):
        self.rules = rules
        self.llm = llm

    def classify(self, task: Task) -> TaskTags:
        base = self.rules.classify(task)
        if self.llm is None:
            return base
        try:
            refined = self.llm.classify(task)
        except Exception:
            return base
        return refined or base


def parse_tag_json(raw: str) -> TaskTags | None:
    match = re.search(r"\{.*\}", raw, flags=re.DOTALL)
    if not match:
        return None
    try:
        data = json.loads(match.group(0))
    except json.JSONDecodeError:
        return None
    if not isinstance(data, dict):
        return None
    task_type = str(data.get("type") or "other").lower()
    difficulty = str(data.get("difficulty") or "medium").lower()
    if task_type not in TASK_TYPES or difficulty not in DIFFICULTIES:
        return None
    language = str(data.get("language") or "unknown").strip().lower() or "unknown"
    return TaskTags(
        type=task_type,
        difficulty=difficulty,
        language=language[:40],
        needs_vision=bool(data.get("needs_vision")),
        cost_sensitive=bool(data.get("cost_sensitive")),
    )


def _has_image(attachments: list[str]) -> bool:
    for item in attachments:
        suffix = item.lower().rsplit(".", 1)
        if len(suffix) == 2 and f".{suffix[1]}" in _IMAGE_SUFFIXES:
            return True
    return False


def _language(text: str, attachments: list[str]) -> str:
    for item in attachments:
        lower = item.lower()
        for suffix, name in (
            (".py", "python"),
            (".swift", "swift"),
            (".ts", "typescript"),
            (".tsx", "typescript"),
            (".js", "javascript"),
            (".go", "go"),
            (".rs", "rust"),
            (".java", "java"),
            (".md", "markdown"),
        ):
            if lower.endswith(suffix):
                return name
    for needle, name in _LANGUAGES:
        if needle in text:
            return name
    return "unknown"
