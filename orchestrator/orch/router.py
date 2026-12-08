from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, Callable

from orch.bandit import Bandit
from orch.deepseek import ROUTER_SYSTEM, complete_chat, parse_router_json
from orch.models import AgentProfile, Health, Task, TaskTags, Weights

STRATEGY_LABELS = {
    "single": "单个",
    "race": "赛马",
    "pipeline": "流水线",
}


@dataclass
class Score:
    name: str
    display_name: str
    score: float
    skill: float
    success_rate: float
    cost_penalty: float
    latency_penalty: float
    queue_penalty: float
    gui_penalty: float
    sampled: bool
    success_mean: float = 0.0
    observations: int = 0

    def to_dict(self) -> dict:
        return {
            "name": self.name,
            "display_name": self.display_name,
            "score": round(self.score, 4),
            "skill": round(self.skill, 4),
            "success_rate": round(self.success_rate, 4),
            "success_mean": round(self.success_mean, 4),
            "observations": self.observations,
            "cost_penalty": round(self.cost_penalty, 4),
            "latency_penalty": round(self.latency_penalty, 4),
            "queue_penalty": round(self.queue_penalty, 4),
            "gui_penalty": round(self.gui_penalty, 4),
            "sampled": self.sampled,
        }


@dataclass
class RouteDecision:
    strategy: str
    tags: TaskTags
    ranked: list[Score] = field(default_factory=list)
    chosen: list[str] = field(default_factory=list)
    fallback: list[str] = field(default_factory=list)
    skipped: list[dict] = field(default_factory=list)
    roles: dict[str, str | None] | None = None
    explanation: str = ""
    note: str = ""
    source: str = "rules"
    reason: str = ""

    def to_dict(self) -> dict:
        return {
            "strategy": self.strategy,
            "tags": self.tags.to_dict(),
            "ranked": [item.to_dict() for item in self.ranked],
            "chosen": list(self.chosen),
            "fallback": list(self.fallback),
            "skipped": list(self.skipped),
            "roles": self.roles,
            "explanation": self.explanation,
            "note": self.note,
            "source": self.source,
            "reason": self.reason,
        }


def score_agent(
    profile: AgentProfile,
    tags: TaskTags,
    success_rate: float,
    queue_depth: float,
    weights: Weights,
    success_mean: float | None = None,
    observations: int = 0,
) -> Score:
    skill = profile.skill_for(tags)
    cost_weight = weights.cost * (weights.cost_sensitive_multiplier if tags.cost_sensitive else 1.0)
    cost_penalty = cost_weight * profile.cost
    latency_penalty = weights.latency * (1.0 - profile.speed)
    queue_penalty = weights.queue * float(queue_depth)
    total = skill * success_rate - cost_penalty - latency_penalty - queue_penalty
    return Score(
        name=profile.name,
        display_name=profile.display_name,
        score=total,
        skill=skill,
        success_rate=success_rate,
        cost_penalty=cost_penalty,
        latency_penalty=latency_penalty,
        queue_penalty=queue_penalty,
        gui_penalty=0.0,
        sampled=False,
        success_mean=success_rate if success_mean is None else success_mean,
        observations=observations,
    )


def classify_rules(prompt: str) -> TaskTags:
    if any(word in prompt for word in ("审查", "评审", "review")):
        kind = "review"
    elif any(word in prompt for word in ("测试", "test", "pytest")):
        kind = "test"
    elif any(word in prompt for word in ("重构", "refactor")):
        kind = "refactor"
    elif any(word in prompt for word in ("文档", "readme", "说明")):
        kind = "docs"
    elif any(word in prompt for word in ("修复", "bug", "崩溃")):
        kind = "bugfix"
    elif any(word in prompt for word in ("方案", "设计", "计划")):
        kind = "plan"
    elif any(word in prompt for word in ("实现", "添加", "功能", "写一个")):
        kind = "feature"
    else:
        kind = "other"
    difficulty = "hard" if any(word in prompt for word in ("重构", "架构", "迁移")) else "medium"
    vision = any(word in prompt for word in ("截图", "图片", "界面"))
    return TaskTags(type=kind, difficulty=difficulty, needs_vision=vision)


def render_explanation(
    strategy: str,
    names: list[str],
    source: str,
    reason: str,
    note: str,
) -> str:
    label = STRATEGY_LABELS.get(strategy, strategy)
    who = "、".join(names) if names else "没有可用的客户端"
    if not names:
        text = f"没有可以派发的客户端。{note}".strip()
        return text
    if source == "deepseek":
        text = f"交给 {who}，走{label}。{reason}".strip()
    else:
        text = f"交给 {who}，走{label}。这次按规则选的，没有用 DeepSeek。"
    if note:
        text = f"{text}{note}"
    return text


def route(
    task: Task,
    profiles: list[AgentProfile],
    health: dict[str, Health],
    bandit: Bandit,
    weights: Weights,
    api_key: str = "",
    explore: bool = True,
    disabled_reasons: dict[str, str] | None = None,
    complete: Callable[..., str] = complete_chat,
) -> RouteDecision:
    disabled_reasons = disabled_reasons or {}
    tags = classify_rules(task.prompt)
    skipped: list[dict] = []
    usable: list[AgentProfile] = []
    for profile in profiles:
        if not profile.implemented:
            skipped.append({"name": profile.name, "reason": disabled_reasons.get(profile.name) or "已停用"})
            continue
        item = health.get(profile.name)
        if item is None or not item.ok:
            skipped.append({"name": profile.name, "reason": item.reason if item else "不可用"})
            continue
        usable.append(profile)

    ranked: list[Score] = []
    by_name = {profile.name: profile for profile in usable}
    for profile in usable:
        mean = bandit.mean(profile.name, tags.type)
        observations = bandit.observations(profile.name, tags.type)
        rate = bandit.sample(profile.name, tags.type) if explore else mean
        scored = score_agent(
            profile,
            tags,
            rate,
            0.0,
            weights,
            success_mean=mean,
            observations=observations,
        )
        scored.sampled = explore
        ranked.append(scored)
    ranked.sort(key=lambda item: item.score, reverse=True)

    source = "rules"
    reason = ""
    note = ""
    strategy = task.strategy if task.strategy in {"single", "race", "pipeline"} else "auto"
    chosen: list[str] = []
    roles: dict[str, str | None] | None = None
    deepseek_failed = False

    if strategy == "single" and task.agent:
        if task.agent in by_name:
            chosen = [task.agent]
            strategy = "single"
        else:
            note = "指定的客户端现在不能用。"
    elif strategy == "pipeline":
        strategy, chosen, roles, pipeline_note = _pipeline(ranked, by_name)
        note = pipeline_note
    elif api_key.strip():
        try:
            parsed = _ask(api_key.strip(), task, usable, strategy, complete)
            source = "deepseek"
            reason = str(parsed.get("reason") or "").strip()
            if strategy == "auto":
                wanted = str(parsed.get("strategy") or "single")
                strategy = wanted if wanted in {"single", "race"} else "single"
            picked = [str(item) for item in (parsed.get("clients") or []) if str(item) in by_name]
            chosen = _fit_count(strategy, picked, [item.name for item in ranked])
        except Exception as exc:
            deepseek_failed = True
            note = f"DeepSeek 没有答上（{exc}），已改用规则。"
            source = "rules"
    else:
        note = "没有 DeepSeek 密钥，已改用规则。"

    if not chosen:
        if source == "deepseek":
            note = "DeepSeek 的选择不在可用客户端里，已改用规则。"
            source = "rules"
            reason = ""
        rules_strategy, rules_chosen, rules_roles, rules_note = _rules(task, ranked, by_name, strategy)
        strategy = rules_strategy
        chosen = rules_chosen
        roles = rules_roles
        if rules_note and not deepseek_failed:
            note = (note + rules_note).strip()
        elif rules_note and deepseek_failed:
            note = note
    elif strategy == "pipeline" and roles is None:
        strategy, chosen, roles, pipeline_note = _pipeline(ranked, by_name)
        note = (note + pipeline_note).strip()

    names = [by_name[item].display_name for item in chosen if item in by_name]
    explanation = render_explanation(strategy, names, source, reason, note)
    return RouteDecision(
        strategy=strategy,
        tags=tags,
        ranked=ranked,
        chosen=chosen,
        fallback=[item.name for item in ranked if item.name not in chosen],
        skipped=skipped,
        roles=roles,
        explanation=explanation,
        note=note,
        source=source,
        reason=reason,
    )


def _ask(api_key: str, task: Task, usable: list[AgentProfile], strategy: str, complete: Callable[..., str]) -> dict:
    catalog = [
        {"id": profile.name, "name": profile.display_name, "skills": profile.skills}
        for profile in usable
    ]
    hint = "按任务内容决定 single 或 race。" if strategy == "auto" else f"strategy 必须是 {strategy}。"
    if strategy == "race":
        hint += "clients 选 2 个，最多 3 个。"
    if strategy == "single":
        hint += "clients 只选 1 个。"
    messages = [
        {"role": "system", "content": ROUTER_SYSTEM},
        {
            "role": "user",
            "content": f"任务：{task.prompt}\n项目目录：{task.project or '无'}\n{hint}\n可选客户端：{catalog}",
        },
    ]
    return parse_router_json(complete(api_key, messages))


def _fit_count(strategy: str, picked: list[str], ranked_names: list[str]) -> list[str]:
    unique: list[str] = []
    for name in picked:
        if name not in unique:
            unique.append(name)
    if strategy == "race":
        if len(unique) >= 2:
            return unique[:3]
        for name in ranked_names:
            if name not in unique:
                unique.append(name)
            if len(unique) >= 2:
                break
        return unique[:3]
    if strategy == "single":
        return unique[:1]
    return unique


def _rules(
    task: Task,
    ranked: list[Score],
    by_name: dict[str, AgentProfile],
    requested: str,
) -> tuple[str, list[str], dict[str, str | None] | None, str]:
    names = [item.name for item in ranked]
    if not names:
        return "single", [], None, ""
    strategy = requested
    if strategy == "auto":
        if any(word in task.prompt for word in ("比较", "赛马", "哪个更好", "两种")) and len(names) >= 2:
            strategy = "race"
        else:
            strategy = "single"
    if strategy == "race":
        if len(names) < 2:
            return "single", names[:1], None, "可用的客户端不够两个，赛马改成了单个。"
        width = 3 if len(names) >= 3 and any(word in task.prompt for word in ("三个", "都试试")) else 2
        return "race", names[:width], None, ""
    if strategy == "pipeline":
        return _pipeline(ranked, by_name)
    if strategy == "single" and task.agent and task.agent in names:
        return "single", [task.agent], None, ""
    return "single", names[:1], None, ""


def _pipeline(
    ranked: list[Score],
    by_name: dict[str, AgentProfile],
) -> tuple[str, list[str], dict[str, str | None] | None, str]:
    if not ranked:
        return "single", [], None, "没有可用的客户端，流水线没能开始。"
    if len(ranked) == 1:
        only = ranked[0].name
        return "single", [only], None, "可用的客户端不够两个，流水线改成了单个。"

    def pick(skill: str, used: set[str], allow_reuse: bool) -> str:
        pool = list(by_name.values())

        def value(profile: AgentProfile) -> float:
            return float(profile.skills.get(skill, profile.skills.get("default", 0.5)))

        fresh = [profile for profile in pool if profile.name not in used]
        source = fresh or (pool if allow_reuse else [])
        source.sort(key=value, reverse=True)
        return source[0].name

    used: set[str] = set()
    plan = pick("plan", used, False)
    used.add(plan)
    code = pick("feature", used, False)
    used.add(code)
    review = pick("review", used, True)
    roles = {"plan": plan, "code": code, "review": review}
    order: list[str] = []
    for name in (plan, code, review):
        if name not in order:
            order.append(name)
    note = ""
    if len(by_name) < 3 and review in {plan, code}:
        note = "客户端不够三个，审查复用了前面的一个。"
    return "pipeline", order, roles, note
