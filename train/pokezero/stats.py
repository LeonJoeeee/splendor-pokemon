"""Seat-rotated evaluation statistics (2P/3P/4P) & Bradley-Terry Elo helpers."""

from __future__ import annotations

import math
from typing import Sequence

import numpy as np


def summarize_seat_rotated_scores(
    game_scores: Sequence[float] | np.ndarray,
    num_players: int = 2,
    n_bootstrap: int = 10000,
    seed: int = 42,
) -> dict:
    """Computes seat-rotated win rate & 95% independent-seed bootstrap CI.

    `game_scores` must have length `K * num_players`, where each block of `num_players`
    entries shares the exact same deck seed with challenger playing seats `0..num_players-1`.
    """
    arr = np.asarray(game_scores, dtype=np.float64)
    if num_players < 2 or num_players > 4:
        raise ValueError(f"num_players must be in 2..4, got {num_players}")
    if arr.size == 0 or arr.size % num_players != 0:
        raise ValueError(
            f"Expected non-empty multiple of {num_players} game scores, got {arr.size}"
        )

    mat = arr.reshape(-1, num_players)  # [K, N]
    k = mat.shape[0]
    seed_means = mat.mean(axis=1)  # K independent seed-group observations
    mean_wr = float(seed_means.mean())
    seat_wrs = [float(mat[:, s].mean()) for s in range(num_players)]

    rng = np.random.default_rng(seed)
    idx = rng.integers(0, k, size=(n_bootstrap, k))
    boot_means = seed_means[idx].mean(axis=1)
    ci_low, ci_high = np.quantile(boot_means, [0.025, 0.975])

    out: dict = {
        "num_players": int(num_players),
        "num_seeds": float(k),
        "num_pairs": float(k),
        "num_games": float(arr.size),
        "win_rate": mean_wr,
        "ci95_low": float(ci_low),
        "ci95_high": float(ci_high),
        "as_seat_win_rates": [round(x, 4) for x in seat_wrs],
        "as_p0_win_rate": seat_wrs[0],
        "as_p1_win_rate": seat_wrs[1],
        "sole_wins": float(np.sum(arr >= 0.999)),
        "shared_ties": float(np.sum((arr > 0.001) & (arr < 0.999))),
        "losses": float(np.sum(arr <= 0.001)),
    }
    return out


def summarize_paired_scores(
    game_scores: Sequence[float] | np.ndarray,
    n_bootstrap: int = 10000,
    seed: int = 42,
) -> dict:
    """2-player convenience wrapper over summarize_seat_rotated_scores."""
    return summarize_seat_rotated_scores(
        game_scores, num_players=2, n_bootstrap=n_bootstrap, seed=seed
    )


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
    """Fits maximum-likelihood Bradley-Terry Elo ratings from head-to-head match totals."""
    idx_map = {name: i for i, name in enumerate(player_names)}
    n = len(player_names)
    wins = np.zeros((n, n), dtype=np.float64)
    games = np.zeros((n, n), dtype=np.float64)

    for a, b, sa, ng in match_records:
        ia, ib = idx_map[a], idx_map[b]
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
