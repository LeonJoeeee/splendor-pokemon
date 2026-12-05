"""ctypes bridge to C++17 libpokezero.so (unified 2P/3P/4P MaxN, auto-builds if stale)."""

from __future__ import annotations

import ctypes
import subprocess
from pathlib import Path
from typing import Callable

import numpy as np

CPP_DIR = Path(__file__).resolve().parents[1] / "cpp"
LIB_PATH = CPP_DIR / "libpokezero.so"
CPP_SOURCES = [
    CPP_DIR / "cards_data.hpp",
    CPP_DIR / "engine.hpp",
    CPP_DIR / "action_map.hpp",
    CPP_DIR / "features.hpp",
    CPP_DIR / "mcts_lib.cpp",
]

_C_FLOAT_P = ctypes.POINTER(ctypes.c_float)
_C_UINT8_P = ctypes.POINTER(ctypes.c_uint8)
_C_INT32_P = ctypes.POINTER(ctypes.c_int32)
_C_INT64_P = ctypes.POINTER(ctypes.c_int64)
_C_VOID_P = ctypes.c_void_p

GLOBAL_DIM = 176
NUM_CARD_SLOTS = 26
CARD_FEAT_DIM = 58
NUM_ACTIONS = 80
MAX_SEATS = 4
SEAT_ACTIVE_INDICES = (79, 103, 127, 151)


def build_shared_lib(force: bool = False) -> Path:
    needs_build = force or not LIB_PATH.exists()
    if not needs_build:
        lib_mtime = LIB_PATH.stat().st_mtime
        needs_build = any(src.stat().st_mtime > lib_mtime for src in CPP_SOURCES)
    if needs_build:
        cmd = [
            "g++",
            "-std=c++17",
            "-O3",
            "-march=native",
            "-fopenmp",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-shared",
            "-fPIC",
            str(CPP_DIR / "mcts_lib.cpp"),
            "-o",
            str(LIB_PATH),
        ]
        subprocess.run(cmd, check=True)
    return LIB_PATH


_LIB_SINGLETON: ctypes.CDLL | None = None


def load_lib(force_rebuild: bool = False) -> ctypes.CDLL:
    global _LIB_SINGLETON
    if _LIB_SINGLETON is not None and not force_rebuild:
        return _LIB_SINGLETON

    path = build_shared_lib(force=force_rebuild)
    lib = ctypes.CDLL(str(path))

    lib.pz_global_dim.restype = ctypes.c_int
    lib.pz_num_card_slots.restype = ctypes.c_int
    lib.pz_card_feat_dim.restype = ctypes.c_int
    lib.pz_num_actions.restype = ctypes.c_int
    lib.pz_max_seats.restype = ctypes.c_int

    assert lib.pz_global_dim() == GLOBAL_DIM
    assert lib.pz_num_card_slots() == NUM_CARD_SLOTS
    assert lib.pz_card_feat_dim() == CARD_FEAT_DIM
    assert lib.pz_num_actions() == NUM_ACTIONS
    assert lib.pz_max_seats() == MAX_SEATS

    # SelfPlayPool
    lib.pz_pool_create.argtypes = [
        ctypes.c_int,
        ctypes.c_uint64,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_float,
    ]
    lib.pz_pool_create.restype = _C_VOID_P
    lib.pz_pool_destroy.argtypes = [_C_VOID_P]
    lib.pz_pool_step_collect.argtypes = [_C_VOID_P, _C_FLOAT_P, _C_FLOAT_P, _C_UINT8_P]
    lib.pz_pool_step_collect.restype = ctypes.c_int
    lib.pz_pool_step_apply.argtypes = [_C_VOID_P, _C_FLOAT_P, _C_FLOAT_P]
    lib.pz_pool_completed_count.argtypes = [_C_VOID_P]
    lib.pz_pool_completed_count.restype = ctypes.c_int
    lib.pz_pool_stats.argtypes = [_C_VOID_P, _C_INT64_P, _C_INT64_P, _C_INT64_P]
    lib.pz_pool_drain_samples.argtypes = [
        _C_VOID_P,
        ctypes.c_int,
        _C_FLOAT_P,
        _C_FLOAT_P,
        _C_UINT8_P,
        _C_FLOAT_P,
        _C_FLOAT_P,
        _C_FLOAT_P,
        _C_FLOAT_P,
        _C_FLOAT_P,
    ]
    lib.pz_pool_drain_samples.restype = ctypes.c_int

    # ArenaPool (full N-seat rotation)
    lib.pz_arena_create.argtypes = [
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_uint32,
        ctypes.c_uint32,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
    ]
    lib.pz_arena_create.restype = _C_VOID_P
    lib.pz_arena_destroy.argtypes = [_C_VOID_P]
    lib.pz_arena_step_collect.argtypes = [
        _C_VOID_P,
        _C_FLOAT_P,
        _C_FLOAT_P,
        _C_UINT8_P,
        _C_INT32_P,
    ]
    lib.pz_arena_step_collect.restype = ctypes.c_int
    lib.pz_arena_step_apply.argtypes = [_C_VOID_P, _C_FLOAT_P, _C_FLOAT_P]
    lib.pz_arena_results.argtypes = [_C_VOID_P, _C_FLOAT_P, _C_INT32_P, _C_UINT8_P]

    # Single Game + Single Search
    lib.pz_game_create.argtypes = [ctypes.c_int, ctypes.c_uint32, ctypes.c_int]
    lib.pz_game_create.restype = _C_VOID_P
    lib.pz_game_destroy.argtypes = [_C_VOID_P]
    lib.pz_game_clone.argtypes = [_C_VOID_P]
    lib.pz_game_clone.restype = _C_VOID_P
    lib.pz_game_is_over.argtypes = [_C_VOID_P]
    lib.pz_game_is_over.restype = ctypes.c_int
    lib.pz_game_current_player.argtypes = [_C_VOID_P]
    lib.pz_game_current_player.restype = ctypes.c_int
    lib.pz_game_turn_number.argtypes = [_C_VOID_P]
    lib.pz_game_turn_number.restype = ctypes.c_int
    lib.pz_game_awaiting_discard.argtypes = [_C_VOID_P]
    lib.pz_game_awaiting_discard.restype = ctypes.c_int
    lib.pz_game_awaiting_evolve.argtypes = [_C_VOID_P]
    lib.pz_game_awaiting_evolve.restype = ctypes.c_int
    lib.pz_game_player_points.argtypes = [_C_VOID_P, ctypes.c_int]
    lib.pz_game_player_points.restype = ctypes.c_int
    lib.pz_game_player_score.argtypes = [_C_VOID_P, ctypes.c_int]
    lib.pz_game_player_score.restype = ctypes.c_float
    lib.pz_game_legal_mask.argtypes = [_C_VOID_P, _C_UINT8_P]
    lib.pz_game_legal_mask.restype = ctypes.c_int
    lib.pz_game_encode_obs.argtypes = [_C_VOID_P, ctypes.c_int, _C_FLOAT_P, _C_FLOAT_P]
    lib.pz_game_apply_rl_action.argtypes = [_C_VOID_P, ctypes.c_int]
    lib.pz_game_apply_rl_action.restype = ctypes.c_int
    lib.pz_game_pass.argtypes = [_C_VOID_P]
    lib.pz_game_mutate_hidden_for_test.argtypes = [_C_VOID_P, ctypes.c_int]
    lib.pz_game_mutate_hidden_for_test.restype = ctypes.c_int
    lib.pz_game_describe_rl_action.argtypes = [
        _C_VOID_P,
        ctypes.c_int,
        ctypes.c_char_p,
        ctypes.c_int,
    ]
    lib.pz_game_describe_rl_action.restype = ctypes.c_int
    lib.pz_game_apply_canonical_action.argtypes = [_C_VOID_P, ctypes.c_char_p]
    lib.pz_game_apply_canonical_action.restype = ctypes.c_int
    lib.pz_game_fingerprint.argtypes = [_C_VOID_P, ctypes.c_char_p, ctypes.c_int]
    lib.pz_game_fingerprint.restype = ctypes.c_int

    lib.pz_search_create.restype = _C_VOID_P
    lib.pz_search_destroy.argtypes = [_C_VOID_P]
    lib.pz_search_start.argtypes = [
        _C_VOID_P,
        _C_VOID_P,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
    ]
    lib.pz_search_start.restype = ctypes.c_int
    lib.pz_search_needs_eval.argtypes = [_C_VOID_P, _C_FLOAT_P, _C_FLOAT_P, _C_UINT8_P]
    lib.pz_search_needs_eval.restype = ctypes.c_int
    lib.pz_search_apply_eval.argtypes = [_C_VOID_P, _C_FLOAT_P, _C_FLOAT_P]
    lib.pz_search_apply_eval.restype = ctypes.c_int
    lib.pz_search_result.argtypes = [_C_VOID_P, _C_FLOAT_P]
    lib.pz_search_result.restype = ctypes.c_int

    lib.pz_generate_ismc_games.argtypes = [
        ctypes.c_int,
        ctypes.c_uint32,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        _C_FLOAT_P,
        _C_FLOAT_P,
        _C_UINT8_P,
        _C_FLOAT_P,
        _C_FLOAT_P,
        _C_FLOAT_P,
        _C_FLOAT_P,
        _C_FLOAT_P,
    ]
    lib.pz_generate_ismc_games.restype = ctypes.c_int

    _LIB_SINGLETON = lib
    return lib


class SelfPlayPool:
    def __init__(
        self,
        num_games: int = 256,
        base_seed: int = 100000,
        player_mix_mode: int = 0,  # 0=mixed 25% 2P / 25% 3P / 50% 4P; 2/3/4=fixed
        fast_worlds: int = 1,
        fast_m: int = 4,
        fast_sims: int = 24,
        full_worlds: int = 2,
        full_m: int = 8,
        full_sims: int = 128,
        full_prob: float = 0.25,
    ) -> None:
        self.lib = load_lib()
        self.num_games = num_games
        self.player_mix_mode = player_mix_mode
        self._ptr = self.lib.pz_pool_create(
            num_games,
            base_seed,
            player_mix_mode,
            fast_worlds,
            fast_m,
            fast_sims,
            full_worlds,
            full_m,
            full_sims,
            full_prob,
        )
        self._buf_g = np.zeros((num_games, GLOBAL_DIM), dtype=np.float32)
        self._buf_c = np.zeros((num_games, NUM_CARD_SLOTS, CARD_FEAT_DIM), dtype=np.float32)
        self._buf_m = np.zeros((num_games, NUM_ACTIONS), dtype=np.uint8)
        self._last_batch = 0

    def close(self) -> None:
        if self._ptr:
            self.lib.pz_pool_destroy(self._ptr)
            self._ptr = None

    def __del__(self) -> None:
        self.close()

    def step_collect(self) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
        b = self.lib.pz_pool_step_collect(
            self._ptr,
            self._buf_g.ctypes.data_as(_C_FLOAT_P),
            self._buf_c.ctypes.data_as(_C_FLOAT_P),
            self._buf_m.ctypes.data_as(_C_UINT8_P),
        )
        self._last_batch = b
        return self._buf_g[:b], self._buf_c[:b], self._buf_m[:b]

    def step_apply(self, logits: np.ndarray, win_probs: np.ndarray) -> None:
        logits_c = np.ascontiguousarray(logits, dtype=np.float32)
        win_c = np.ascontiguousarray(win_probs, dtype=np.float32)
        if logits_c.shape != (self._last_batch, NUM_ACTIONS) or win_c.shape != (self._last_batch, MAX_SEATS):
            raise ValueError(
                f"Expected logits ({self._last_batch}, {NUM_ACTIONS}) & win_probs ({self._last_batch}, {MAX_SEATS}), "
                f"got {logits_c.shape} & {win_c.shape}"
            )
        self.lib.pz_pool_step_apply(
            self._ptr,
            logits_c.ctypes.data_as(_C_FLOAT_P),
            win_c.ctypes.data_as(_C_FLOAT_P),
        )

    def completed_count(self) -> int:
        return int(self.lib.pz_pool_completed_count(self._ptr))

    def stats(self) -> tuple[int, int, int]:
        g = ctypes.c_int64()
        t = ctypes.c_int64()
        s = ctypes.c_int64()
        self.lib.pz_pool_stats(self._ptr, ctypes.byref(g), ctypes.byref(t), ctypes.byref(s))
        return int(g.value), int(t.value), int(s.value)

    def drain_samples(self, max_count: int = 65536) -> dict[str, np.ndarray]:
        avail = min(max_count, self.completed_count())
        if avail <= 0:
            return {}
        out_g = np.empty((avail, GLOBAL_DIM), dtype=np.float32)
        out_c = np.empty((avail, NUM_CARD_SLOTS, CARD_FEAT_DIM), dtype=np.float32)
        out_m = np.empty((avail, NUM_ACTIONS), dtype=np.uint8)
        out_pi = np.empty((avail, NUM_ACTIONS), dtype=np.float32)
        out_pw = np.empty((avail,), dtype=np.float32)
        out_win = np.empty((avail, MAX_SEATS), dtype=np.float32)
        out_sd = np.empty((avail, MAX_SEATS), dtype=np.float32)
        out_rt = np.empty((avail,), dtype=np.float32)

        n = self.lib.pz_pool_drain_samples(
            self._ptr,
            avail,
            out_g.ctypes.data_as(_C_FLOAT_P),
            out_c.ctypes.data_as(_C_FLOAT_P),
            out_m.ctypes.data_as(_C_UINT8_P),
            out_pi.ctypes.data_as(_C_FLOAT_P),
            out_pw.ctypes.data_as(_C_FLOAT_P),
            out_win.ctypes.data_as(_C_FLOAT_P),
            out_sd.ctypes.data_as(_C_FLOAT_P),
            out_rt.ctypes.data_as(_C_FLOAT_P),
        )
        return {
            "obs_global": out_g[:n],
            "obs_cards": out_c[:n],
            "legal_mask": out_m[:n],
            "policy_target": out_pi[:n],
            "policy_weight": out_pw[:n],
            "win_target": out_win[:n],
            "score_diff": out_sd[:n],
            "rem_turns": out_rt[:n],
        }


def run_batched_arena(
    eval_challenger: Callable[[np.ndarray, np.ndarray, np.ndarray], tuple[np.ndarray, np.ndarray]],
    num_seeds: int | None = None,
    num_pairs: int | None = None,  # backwards-compat alias for num_seeds
    num_players: int = 2,
    seed_base: int = 200000,
    seed_stride: int = 97,
    opponent_mode: int = 1,  # 0=modelB, 1=Legacy1Ply, 2=ISMC-320
    ismc_rollouts: int = 320,
    ch_worlds: int = 4,
    ch_m: int = 16,
    ch_sims: int = 256,
    eval_opponent: Callable[[np.ndarray, np.ndarray, np.ndarray], tuple[np.ndarray, np.ndarray]] | None = None,
    op_worlds: int = 4,
    op_m: int = 16,
    op_sims: int = 256,
) -> dict[str, np.ndarray]:
    """Runs num_seeds * num_players seat-rotated games (challenger plays every seat 0..N-1)."""
    n_seeds = num_seeds if num_seeds is not None else (num_pairs if num_pairs is not None else 20)
    if num_players < 2 or num_players > 4:
        raise ValueError(f"num_players must be in 2..4, got {num_players}")
    lib = load_lib()
    num_games = n_seeds * num_players
    ptr = lib.pz_arena_create(
        num_players,
        n_seeds,
        seed_base,
        seed_stride,
        opponent_mode,
        ismc_rollouts,
        ch_worlds,
        ch_m,
        ch_sims,
        op_worlds,
        op_m,
        op_sims,
    )
    buf_g = np.zeros((num_games, GLOBAL_DIM), dtype=np.float32)
    buf_c = np.zeros((num_games, NUM_CARD_SLOTS, CARD_FEAT_DIM), dtype=np.float32)
    buf_m = np.zeros((num_games, NUM_ACTIONS), dtype=np.uint8)
    buf_mid = np.zeros((num_games,), dtype=np.int32)
    try:
        while True:
            b = lib.pz_arena_step_collect(
                ptr,
                buf_g.ctypes.data_as(_C_FLOAT_P),
                buf_c.ctypes.data_as(_C_FLOAT_P),
                buf_m.ctypes.data_as(_C_UINT8_P),
                buf_mid.ctypes.data_as(_C_INT32_P),
            )
            if b == 0:
                break
            g_b, c_b, m_b, mid_b = buf_g[:b], buf_c[:b], buf_m[:b], buf_mid[:b]
            if opponent_mode != 0 or eval_opponent is None:
                logits, win_probs = eval_challenger(g_b, c_b, m_b)
            else:
                logits = np.empty((b, NUM_ACTIONS), dtype=np.float32)
                win_probs = np.empty((b, MAX_SEATS), dtype=np.float32)
                idx0 = np.where(mid_b == 0)[0]
                idx1 = np.where(mid_b == 1)[0]
                if len(idx0) > 0:
                    l0, v0 = eval_challenger(g_b[idx0], c_b[idx0], m_b[idx0])
                    logits[idx0], win_probs[idx0] = l0, v0
                if len(idx1) > 0:
                    l1, v1 = eval_opponent(g_b[idx1], c_b[idx1], m_b[idx1])
                    logits[idx1], win_probs[idx1] = l1, v1
            logits_c = np.ascontiguousarray(logits, dtype=np.float32)
            win_c = np.ascontiguousarray(win_probs, dtype=np.float32)
            if logits_c.shape != (b, NUM_ACTIONS) or win_c.shape != (b, MAX_SEATS):
                raise ValueError(
                    f"Arena eval shape mismatch: expected ({b}, {NUM_ACTIONS}) & ({b}, {MAX_SEATS}), "
                    f"got {logits_c.shape} & {win_c.shape}"
                )
            lib.pz_arena_step_apply(
                ptr,
                logits_c.ctypes.data_as(_C_FLOAT_P),
                win_c.ctypes.data_as(_C_FLOAT_P),
            )

        scores = np.empty((num_games,), dtype=np.float32)
        turns = np.empty((num_games,), dtype=np.int32)
        stalemates = np.empty((num_games,), dtype=np.uint8)
        lib.pz_arena_results(
            ptr,
            scores.ctypes.data_as(_C_FLOAT_P),
            turns.ctypes.data_as(_C_INT32_P),
            stalemates.ctypes.data_as(_C_UINT8_P),
        )
        return {"scores": scores, "turns": turns, "stalemates": stalemates}
    finally:
        lib.pz_arena_destroy(ptr)


class SingleGame:
    """Interactive C++ 2P/3P/4P RLState handle (used by Dart Arena bridge & tests)."""

    def __init__(self, seed: int, num_players: int = 2, evolve_from_reserved: bool = True, _ptr=None) -> None:
        self.lib = load_lib()
        self.num_players = num_players
        self._ptr = _ptr if _ptr is not None else self.lib.pz_game_create(
            num_players, seed, 1 if evolve_from_reserved else 0
        )

    def close(self) -> None:
        if self._ptr:
            self.lib.pz_game_destroy(self._ptr)
            self._ptr = None

    def __del__(self) -> None:
        self.close()

    def clone(self) -> "SingleGame":
        return SingleGame(0, num_players=self.num_players, _ptr=self.lib.pz_game_clone(self._ptr))

    @property
    def is_over(self) -> bool:
        return bool(self.lib.pz_game_is_over(self._ptr))

    @property
    def current_player(self) -> int:
        return int(self.lib.pz_game_current_player(self._ptr))

    @property
    def turn_number(self) -> int:
        return int(self.lib.pz_game_turn_number(self._ptr))

    @property
    def awaiting_discard(self) -> bool:
        return bool(self.lib.pz_game_awaiting_discard(self._ptr))

    @property
    def awaiting_evolve(self) -> bool:
        return bool(self.lib.pz_game_awaiting_evolve(self._ptr))

    def points(self, idx: int) -> int:
        return int(self.lib.pz_game_player_points(self._ptr, idx))

    def score(self, idx: int) -> float:
        return float(self.lib.pz_game_player_score(self._ptr, idx))

    def legal_mask(self) -> np.ndarray:
        m = np.zeros((NUM_ACTIONS,), dtype=np.uint8)
        self.lib.pz_game_legal_mask(self._ptr, m.ctypes.data_as(_C_UINT8_P))
        return m

    def encode_obs(self, viewer: int) -> tuple[np.ndarray, np.ndarray]:
        g = np.zeros((GLOBAL_DIM,), dtype=np.float32)
        c = np.zeros((NUM_CARD_SLOTS, CARD_FEAT_DIM), dtype=np.float32)
        self.lib.pz_game_encode_obs(
            self._ptr,
            viewer,
            g.ctypes.data_as(_C_FLOAT_P),
            c.ctypes.data_as(_C_FLOAT_P),
        )
        return g, c

    def apply_rl_action(self, act_id: int) -> None:
        ok = self.lib.pz_game_apply_rl_action(self._ptr, act_id)
        if not ok:
            raise ValueError(f"Illegal RL action: {act_id}")

    def pass_turn(self) -> None:
        self.lib.pz_game_pass(self._ptr)

    def describe_rl_action(self, act_id: int) -> str:
        buf = ctypes.create_string_buffer(256)
        n = self.lib.pz_game_describe_rl_action(self._ptr, act_id, buf, 256)
        if n < 0:
            raise ValueError(f"Cannot describe RL action {act_id}")
        return buf.value.decode("utf-8")

    def apply_canonical_action(self, spec: str) -> None:
        ok = self.lib.pz_game_apply_canonical_action(self._ptr, spec.encode("utf-8"))
        if not ok:
            raise ValueError(f"Failed to apply canonical action: {spec}")

    def fingerprint(self) -> str:
        buf = ctypes.create_string_buffer(8192)
        self.lib.pz_game_fingerprint(self._ptr, buf, 8192)
        return buf.value.decode("utf-8")

    def mutate_hidden_for_test(self, opp_idx: int) -> bool:
        return bool(self.lib.pz_game_mutate_hidden_for_test(self._ptr, opp_idx))


def search_single_position(
    game: SingleGame,
    eval_fn: Callable[[np.ndarray, np.ndarray, np.ndarray], tuple[np.ndarray, np.ndarray]],
    num_worlds: int = 4,
    max_considered: int = 16,
    total_sims: int = 256,
    add_gumbel: bool = False,
) -> tuple[int, np.ndarray]:
    """Runs single-position multi-world MaxN search using any Python/PyTorch eval_fn."""
    lib = load_lib()
    sptr = lib.pz_search_create()
    buf_g = np.zeros((1, GLOBAL_DIM), dtype=np.float32)
    buf_c = np.zeros((1, NUM_CARD_SLOTS, CARD_FEAT_DIM), dtype=np.float32)
    buf_m = np.zeros((1, NUM_ACTIONS), dtype=np.uint8)
    out_pi = np.zeros((NUM_ACTIONS,), dtype=np.float32)
    try:
        done = lib.pz_search_start(
            sptr, game._ptr, num_worlds, max_considered, total_sims, 1 if add_gumbel else 0
        )
        while not done:
            needs = lib.pz_search_needs_eval(
                sptr,
                buf_g.ctypes.data_as(_C_FLOAT_P),
                buf_c.ctypes.data_as(_C_FLOAT_P),
                buf_m.ctypes.data_as(_C_UINT8_P),
            )
            if not needs:
                break
            logits, win_probs = eval_fn(buf_g, buf_c, buf_m)
            logits_arr = np.ascontiguousarray(logits, dtype=np.float32)
            win_arr = np.ascontiguousarray(win_probs, dtype=np.float32)
            if logits_arr.shape != (1, NUM_ACTIONS) or win_arr.shape != (1, MAX_SEATS):
                raise ValueError(
                    f"Single-search eval shape mismatch: expected (1, {NUM_ACTIONS}) & (1, {MAX_SEATS}), "
                    f"got {logits_arr.shape} & {win_arr.shape}"
                )
            done = lib.pz_search_apply_eval(
                sptr,
                logits_arr[0].ctypes.data_as(_C_FLOAT_P),
                win_arr[0].ctypes.data_as(_C_FLOAT_P),
            )
        chosen = int(lib.pz_search_result(sptr, out_pi.ctypes.data_as(_C_FLOAT_P)))
        return chosen, out_pi
    finally:
        lib.pz_search_destroy(sptr)


def generate_ismc_warmstart(
    num_games: int,
    seed_base: int = 300000,
    player_mix_mode: int = 0,
    rollouts: int = 160,
) -> dict[str, np.ndarray]:
    """Generates fair 2P/3P/4P ISMC self-play games in parallel via C++ OpenMP."""
    lib = load_lib()
    if num_games <= 0:
        return {}
    max_samples = num_games * 220
    out_g = np.empty((max_samples, GLOBAL_DIM), dtype=np.float32)
    out_c = np.empty((max_samples, NUM_CARD_SLOTS, CARD_FEAT_DIM), dtype=np.float32)
    out_m = np.empty((max_samples, NUM_ACTIONS), dtype=np.uint8)
    out_pi = np.empty((max_samples, NUM_ACTIONS), dtype=np.float32)
    out_pw = np.empty((max_samples,), dtype=np.float32)
    out_win = np.empty((max_samples, MAX_SEATS), dtype=np.float32)
    out_sd = np.empty((max_samples, MAX_SEATS), dtype=np.float32)
    out_rt = np.empty((max_samples,), dtype=np.float32)

    n = lib.pz_generate_ismc_games(
        num_games,
        seed_base,
        player_mix_mode,
        rollouts,
        max_samples,
        out_g.ctypes.data_as(_C_FLOAT_P),
        out_c.ctypes.data_as(_C_FLOAT_P),
        out_m.ctypes.data_as(_C_UINT8_P),
        out_pi.ctypes.data_as(_C_FLOAT_P),
        out_pw.ctypes.data_as(_C_FLOAT_P),
        out_win.ctypes.data_as(_C_FLOAT_P),
        out_sd.ctypes.data_as(_C_FLOAT_P),
        out_rt.ctypes.data_as(_C_FLOAT_P),
    )
    return {
        "obs_global": out_g[:n],
        "obs_cards": out_c[:n],
        "legal_mask": out_m[:n],
        "policy_target": out_pi[:n],
        "policy_weight": out_pw[:n],
        "win_target": out_win[:n],
        "score_diff": out_sd[:n],
        "rem_turns": out_rt[:n],
    }
