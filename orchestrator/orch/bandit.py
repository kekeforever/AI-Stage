from __future__ import annotations

import random

from orch.store import Store


class Bandit:
    """Per-agent, per-task-type Thompson sampling over a Beta posterior.

    The prior is Beta(1, 1). A passing test or an explicit adopt is a success.
    A failing test is a failure. The two signals are separate observations.
    """

    def __init__(self, store: Store, rng: random.Random | None = None):
        self.store = store
        self.rng = rng or random.Random()

    def mean(self, agent: str, task_type: str) -> float:
        alpha, beta = self.store.arm(agent, task_type)
        return alpha / (alpha + beta)

    def observations(self, agent: str, task_type: str) -> int:
        """How many test or adopt results have moved this arm. The Beta(1, 1) prior does not count."""

        alpha, beta = self.store.arm(agent, task_type)
        return max(0, int(round(alpha + beta - 2)))

    def sample(self, agent: str, task_type: str) -> float:
        alpha, beta = self.store.arm(agent, task_type)
        return self.rng.betavariate(alpha, beta)

    def update(self, agent: str, task_type: str, success: bool) -> tuple[float, float]:
        return self.store.bump_arm(agent, task_type, success)
