from __future__ import annotations

import time
from dataclasses import dataclass, field
from typing import Callable

from orch.bandit import Bandit
from orch.models import AgentProfile, Health, Task, TaskTags, Weights

STRATEGY_LABELS = {
    "single": "单智能体",
    "race": "前两名赛马",
    "pipeline": "方案→实现→审查",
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
        }

    def score_of(self, name: str) -> float:
        for item in self.ranked:
            if item.name == name:
                return item.score
        return 0.0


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
    gui_penalty = weights.gui_penalty if profile.channel == "gui" else 0.0
    total = skill * success_rate - cost_penalty - latency_penalty - queue_penalty - gui_penalty
    return Score(
        name=profile.name,
        display_name=profile.display_name,
        score=total,
        skill=skill,
        success_rate=success_rate,
        cost_penalty=cost_penalty,
        latency_penalty=latency_penalty,
        queue_penalty=queue_penalty,
        gui_penalty=gui_penalty,
        sampled=False,
        success_mean=success_rate if success_mean is None else success_mean,
        observations=observations,
    )


def route(
    task: Task,
    profiles: list[AgentProfile],
    health: dict[str, Health],
    bandit: Bandit,
    tags: TaskTags,
    weights: Weights,
    queue_depth: Callable[[AgentProfile], float],
    cooldowns: Callable[[str], float],
    now: float,
    explore: bool,
) -> RouteDecision:
    skipped: list[dict] = []
    available: list[AgentProfile] = []
    for profile in profiles:
        state = health.get(profile.name)
        if state is None:
            skipped.append(_skip(profile, "没有适配器"))
            continue
        if not profile.implemented:
            skipped.append(_skip(profile, state.reason or "这一版还不会把任务发给它"))
            continue
        if not state.ok:
            skipped.append(_skip(profile, state.reason or "不可用"))
            continue
        if task.mode == "cli" and profile.channel != "cli":
            skipped.append(_skip(profile, "这次只要命令行"))
            continue
        if task.mode == "gui" and profile.channel != "gui":
            skipped.append(_skip(profile, "这次只要图形界面"))
            continue
        until = cooldowns(profile.name)
        if until > now:
            skipped.append(_skip(profile, f"额度冷却中，到 {format_local(until)}"))
            continue
        available.append(profile)

    ranked: list[Score] = []
    for profile in available:
        mean = bandit.mean(profile.name, tags.type)
        observed = bandit.observations(profile.name, tags.type)
        success = bandit.sample(profile.name, tags.type) if explore else mean
        scored = score_agent(
            profile,
            tags,
            success,
            queue_depth(profile),
            weights,
            success_mean=mean,
            observations=observed,
        )
        scored.sampled = explore
        ranked.append(scored)
    ranked.sort(key=lambda item: item.score, reverse=True)

    names = [item.name for item in ranked]
    if task.agent and task.agent in names:
        names = [task.agent] + [name for name in names if name != task.agent]
        ranked = _reorder(ranked, names)

    strategy, note = select_strategy(task, tags, len(names))
    roles: dict[str, str | None] | None = None
    if strategy == "single":
        chosen = names[:1]
        fallback = names[1:]
    elif strategy == "race":
        chosen = names[:2]
        fallback = names[2:]
    else:
        roles = _assign_pipeline(names, profiles, tags)
        chosen = [name for name in (roles["plan"], roles["code"], roles["review"]) if name]
        # Preserve order while dropping duplicates (plan and code can be the same person).
        deduped: list[str] = []
        for name in chosen:
            if name not in deduped:
                deduped.append(name)
        chosen = deduped
        fallback = [name for name in names if name not in chosen]

    decision = RouteDecision(
        strategy=strategy,
        tags=tags,
        ranked=ranked,
        chosen=chosen,
        fallback=fallback,
        skipped=skipped,
        roles=roles,
        note=note,
    )
    decision.explanation = explain(decision)
    return decision


def explain(decision: RouteDecision) -> str:
    tags = decision.tags
    bits = [f"任务标记为 {tags.type} / {tags.difficulty}"]
    if tags.language and tags.language != "unknown":
        bits[0] += f"，语言 {tags.language}"
    flags = []
    if tags.needs_vision:
        flags.append("需要看图")
    if tags.cost_sensitive:
        flags.append("偏好低成本")
    if flags:
        bits.append("，".join(flags))
    bits.append(f"策略是{STRATEGY_LABELS.get(decision.strategy, decision.strategy)}")
    if decision.note:
        bits.append(decision.note)
    if decision.ranked:
        top = decision.ranked[0]
        if decision.chosen and decision.chosen[0] != top.name:
            top = next((item for item in decision.ranked if item.name == decision.chosen[0]), top)
        bits.append(_score_sentence(top))
        if len(decision.ranked) > 1:
            bits.append(
                "；".join(
                    f"{item.display_name} 后验均值 {item.success_mean:.2f}（观察 {item.observations} 次）"
                    for item in decision.ranked
                )
            )
    if decision.strategy == "single" and decision.fallback:
        names = "、".join(_display(decision, name) for name in decision.fallback)
        bits.append(f"失败、超时或额度不足时依次改派 {names}")
    if decision.strategy == "race" and len(decision.chosen) == 2:
        bits.append(
            "赛马："
            + " 与 ".join(_display(decision, name) for name in decision.chosen)
            + "，用测试是否通过来分出先后"
        )
    if decision.strategy == "pipeline" and decision.roles:
        plan = _display(decision, decision.roles.get("plan") or "")
        code = _display(decision, decision.roles.get("code") or "")
        review = decision.roles.get("review")
        sentence = f"流水线：{plan} 写方案，{code} 实现"
        if review:
            sentence += f"，{_display(decision, review)} 审查"
        bits.append(sentence)
    if decision.skipped:
        reasons = "；".join(f"{item['display_name']}（{item['reason']}）" for item in decision.skipped)
        bits.append(f"跳过 {reasons}")
    if not decision.chosen:
        bits.append("现在没有可派的智能体")
    return "。".join(bits) + "。"


def select_strategy(task: Task, tags: TaskTags, available: int) -> tuple[str, str]:
    requested = task.strategy if task.strategy in {"single", "race", "pipeline"} else "auto"
    if task.agent and requested == "auto":
        return "single", "已指定智能体，使用单路执行"
    if requested == "race":
        if available < 2:
            return "single", "可用的智能体不足两个，赛马改为单路"
        return "race", ""
    if requested == "pipeline":
        if available < 2:
            return "single", "可用的智能体不足两个，流水线改为单路"
        return "pipeline", ""
    if requested == "single":
        return "single", ""
    if available < 2 or tags.cost_sensitive:
        return "single", ""
    if tags.type in {"refactor", "review"} and tags.difficulty == "hard":
        return "pipeline", "难题重构走方案、实现、审查"
    if tags.difficulty == "hard":
        return "race", "难题且不赶成本，让前两名同时做，再用测试裁决"
    return "single", ""


def _role_skill(profile: AgentProfile, role: str, tags: TaskTags) -> float:
    """Planner uses `plan`, coder uses the task-type skill, reviewer uses `review`.

    Missing `plan` falls back to `default`, not to `review`, so a strong reviewer
    is not automatically chosen to plan.
    """

    if role == "code":
        return profile.skill_for(tags)
    key = "plan" if role == "plan" else "review"
    if key in profile.skills:
        return float(profile.skills[key])
    return float(profile.skills.get("default", 0.5))


def _assign_pipeline(names: list[str], profiles: list[AgentProfile], tags: TaskTags) -> dict[str, str | None]:
    by_name = {profile.name: profile for profile in profiles}
    planner = max(names, key=lambda name: _role_skill(by_name[name], "plan", tags))
    coder = max(names, key=lambda name: _role_skill(by_name[name], "code", tags))
    # Fewer people than stages is fine: the best reviewer runs review even if they also planned.
    reviewer = max(names, key=lambda name: _role_skill(by_name[name], "review", tags))
    return {"plan": planner, "code": coder, "review": reviewer}


def _reorder(ranked: list[Score], names: list[str]) -> list[Score]:
    by_name = {item.name: item for item in ranked}
    return [by_name[name] for name in names if name in by_name]


def format_local(epoch: float) -> str:
    return time.strftime("%Y-%m-%d %H:%M", time.localtime(epoch))


def _score_sentence(top: Score) -> str:
    mean = f"后验均值 {top.success_mean:.2f}（观察 {top.observations} 次）"
    draw = ""
    if top.sampled and abs(top.success_rate - top.success_mean) >= 0.005:
        draw = f"，这次抽样 {top.success_rate:.2f} 只用于排序"
    used = top.success_rate
    return (
        f"首选 {top.display_name}：{mean}{draw}。"
        f"技能 {top.skill:.2f} × {used:.2f}"
        f" − 成本 {top.cost_penalty:.2f}"
        f" − 延迟 {top.latency_penalty:.2f}"
        f" − 队列 {top.queue_penalty:.2f}"
        + (f" − 图形通道 {top.gui_penalty:.2f}" if top.gui_penalty else "")
        + f" = {top.score:.2f}"
    )


def _skip(profile: AgentProfile, reason: str) -> dict:
    return {"name": profile.name, "display_name": profile.display_name, "reason": reason}


def _display(decision: RouteDecision, name: str) -> str:
    for item in decision.ranked:
        if item.name == name:
            return item.display_name
    for item in decision.skipped:
        if item["name"] == name:
            return item["display_name"]
    return name
