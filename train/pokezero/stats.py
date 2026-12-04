"""Paired seed-swap evaluation statistics & Bradley-Terry Elo helpers."""

from __future__ import annotations

import math
from typing import Sequence

import numpy as np


def summarize_paired_scores(
    game_scores: Sequence[float] | np.ndarray,
    n_bootstrap: int = 10000,
    seed: int = 42,
) -> dict[str, float]:
    """Computes paired win rate & 95% paired bootstrap CI over independent seed pairs.

    `game_scores` must have even length 2*K where indices (2*i, 2*i+1) are seat-swapped
    games sharing the exact same deck seed (sole win=1.0, shared tie=0.5, loss=0.0).
    """
    arr = np.asarray(game_scores, dtype=np.float64)
    if arr.size == 0 or arr.size % 2 != 0:
        raise ValueError(f"Expected non-empty even number of game scores, got {arr.size}")

    p0_scores = arr[0::2]
    p1_scores = arr[1::2]
    pair_means = 0.5 * (p0_scores + p1_scores)  # K independent observations in {0, .25, .5, .75, 1}
    k = pair_means.size

    mean_wr = float(pair_means.mean())
    p0_wr = float(p0_scores.mean())
    p1_wr = float(p1_scores.mean())

    rng = np.random.default_rng(seed)
    idx = rng.integers(0, k, size=(n_bootstrap, k))
    boot_means = pair_means[idx].mean(axis=1)
    ci_low, ci_high = np.quantile(boot_means, [0.025, 0.975])

    return {
        "num_pairs": float(k),
        "num_games": float(arr.size),
        "win_rate": mean_wr,
        "ci95_low": float(ci_low),
        "ci95_high": float(ci_high),
        "as_p0_win_rate": p0_wr,
        "as_p1_win_rate": p1_wr,
        "sole_wins": float(np.sum(arr == 1.0)),
        "shared_ties": float(np.sum(arr == 0.5)),
        "losses": float(np.sum(arr == 0.0)),
    }


def win_rate_to_elo_diff(win_rate: float) -> float:
    wr = min(max(win_rate, 1e-4), 1.0 - 1e-4)
    return 400.0 * math.log10(wr / (1.0 - wr))


def fit_bradley_terry_elo(
    player_names: list[str],
    match_records: list[tuple[str, str, float, int]],
    anchor_name: str,
    anchor_elo: float = 1000.0,
    max_iter: int = 2000,
) -> dict[str, float]:
    """Fits maximum-likelihood Bradley-Terry Elo ratings from head-to-head match totals.

    Each record is (player_a, player_b, score_a, num_games) where score_a is total points
    won by player_a across num_games (e.g. 160.5 out of 200). Adds tiny Laplace prior
    (0.25 win/loss) for finite estimates when a matchup is a 100%-0% sweep.
    """
    idx_map = {name: i for i, name in enumerate(player_names)}
    n = len(player_names)
    wins = np.zeros((n, n), dtype=np.float64)
    games = np.zeros((n, n), dtype=np.float64)

    for a, b, sa, ng in match_records:
        ia, ib = idx_map[a], idx_map[b]
        # Tiny symmetric smoothing prevents divergence on 200-0 sweeps
        wins[ia, ib] += sa + 0.25
        wins[ib, ia] += (ng - sa) + 0.25
        games[ia, ib] += ng + 0.5
        games[ib, ia] += ng + 0.5

    strength = np.ones(n, dtype=np.float64)
    for _ in range(max_iter):
        prev = strength.copy()
        for i in range(n):
            num = float(wins[i].sum())
            denom = 0.0
            for j in range(n):
                if i == j or games[i, j] == 0:
                    continue
                denom += games[i, j] / (strength[i] + strength[j])
            if denom > 0:
                strength[i] = max(1e-9, num / denom)
        strength /= np.exp(np.mean(np.log(strength)))
        if np.max(np.abs(strength - prev)) < 1e-10:
            break

    elos = 400.0 * np.log10(strength)
    anchor_idx = idx_map[anchor_name]
    elos = elos - elos[anchor_idx] + anchor_elo
    return {name: float(elos[idx_map[name]]) for name in player_names}
