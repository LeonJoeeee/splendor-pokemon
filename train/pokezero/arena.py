"""Authoritative Arena evaluation suite for PokeZero-2P.

Supports three modes:
1. `dart`: Exact cross-language paired matches directly against the shipped Dart
   `Master (ISMC-320, timeBudgetMs: 0)`, `Trainer`, or `Legacy1Ply` via
   `train/scripts/dart_opponent_bridge.dart`, asserting bit-for-bit C++ == Dart
   state fingerprint agreement on EVERY move!
2. `ladder`: Fast batched GPU/CPU Elo ladder across saved training checkpoints
   + C++ Legacy1Ply & ISMC-320, fitting Bradley-Terry Elo ratings.
3. `latency`: Full end-to-end single-thread CPU move latency benchmark (feature
   encoding + multi-world MCTS traversal + 64 / 256 neural forward passes).
"""

from __future__ import annotations

import argparse
import concurrent.futures
import json
import multiprocessing
import os
import select
import shutil
import subprocess
import time
from pathlib import Path

import numpy as np
import torch

from .cpp_bridge import (
    NUM_ACTIONS,
    SingleGame,
    load_lib,
    run_batched_arena,
    search_single_position,
)
from .model import ModelConfig, PokeZeroNet, load_fp16_bundle
from .stats import fit_bradley_terry_elo, summarize_paired_scores
from .trainer import make_torch_eval_fn

REPO_ROOT = Path(__file__).resolve().parents[2]
DART_BRIDGE_SCRIPT = REPO_ROOT / "train" / "scripts" / "dart_opponent_bridge.dart"
APP_PACKAGE_CONFIG = REPO_ROOT / "app" / ".dart_tool" / "package_config.json"


def _find_dart_bin() -> str:
    found = shutil.which("dart")
    if found:
        return found
    candidate = Path.home() / ".local" / "share" / "sdks" / "flutter" / "bin" / "dart"
    if candidate.exists():
        return str(candidate)
    raise FileNotFoundError("Could not locate `dart` executable on PATH or ~/.local/share/sdks/flutter/bin/dart")


class DartOpponentBridge:
    """Manages one persistent `dart run` opponent bridge subprocess."""

    def __init__(self, rpc_timeout_sec: float = 120.0) -> None:
        self._rpc_timeout_sec = rpc_timeout_sec
        dart_bin = _find_dart_bin()
        self._proc = subprocess.Popen(
            [
                dart_bin,
                "run",
                f"--packages={APP_PACKAGE_CONFIG}",
                str(DART_BRIDGE_SCRIPT),
            ],
            cwd=str(REPO_ROOT),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )

    def _rpc(self, payload: dict) -> dict:
        assert self._proc.stdin is not None and self._proc.stdout is not None
        self._proc.stdin.write(json.dumps(payload) + "\n")
        self._proc.stdin.flush()
        ready, _, _ = select.select([self._proc.stdout], [], [], self._rpc_timeout_sec)
        if not ready:
            self._proc.kill()
            raise TimeoutError(f"Dart bridge timed out after {self._rpc_timeout_sec}s on {payload.get('cmd')}")
        line = self._proc.stdout.readline()
        if not line:
            raise RuntimeError("Dart bridge exited unexpectedly")
        resp = json.loads(line)
        if not resp.get("ok"):
            raise RuntimeError(f"Dart bridge error: {resp.get('error')}")
        return resp

    def new_game(self, seed: int, evolve_from_reserved: bool = True) -> dict:
        return self._rpc({"cmd": "new", "seed": seed, "evolveFromReserved": evolve_from_reserved})

    def apply(self, action_spec: str) -> dict:
        return self._rpc({"cmd": "apply", "action": action_spec})

    def choose_and_apply(self, agent: str) -> dict:
        return self._rpc({"cmd": "choose_and_apply", "agent": agent})

    def close(self) -> None:
        if self._proc.poll() is None:
            try:
                if self._proc.stdin is not None:
                    self._proc.stdin.write('{"cmd":"quit"}\n')
                    self._proc.stdin.flush()
                    self._proc.stdin.close()
            except Exception:
                pass
            try:
                self._proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self._proc.kill()
                self._proc.wait(timeout=3)


def load_model_from_path(path: Path, device: torch.device) -> PokeZeroNet:
    if path.is_dir():
        model = load_fp16_bundle(path).to(device).eval()
        return model
    ckpt = torch.load(path, map_location=device, weights_only=False)
    if "model_config" in ckpt:
        cfg = ModelConfig(**ckpt["model_config"])
        sd = ckpt.get("ema_state_dict") or ckpt["model_state_dict"]
    elif "config" in ckpt:
        cfg = ModelConfig(**ckpt["config"])
        sd = ckpt["state_dict"]
    else:
        raise ValueError(f"Unrecognized checkpoint structure in {path}")
    model = PokeZeroNet(cfg).to(device).eval()
    model.load_state_dict(sd)
    return model


def _play_single_dart_game(
    bridge: DartOpponentBridge,
    eval_fn,
    deck_seed: int,
    challenger_seat: int,
    dart_agent: str,
    num_worlds: int,
    max_considered: int,
    total_sims: int,
) -> dict:
    dart_resp = bridge.new_game(seed=deck_seed, evolve_from_reserved=True)
    cpp_game = SingleGame(seed=deck_seed, num_players=2, evolve_from_reserved=True)
    try:
        assert cpp_game.fingerprint() == dart_resp["fp"], "Initial C++/Dart state mismatch!"
        pz_move_latencies_ms: list[float] = []
        guard = 0

        while not cpp_game.is_over and guard < 600:
            guard += 1
            cur = cpp_game.current_player
            if cur == challenger_seat:
                t0 = time.perf_counter()
                if cpp_game.awaiting_discard:
                    # Assemble complete multi-step non-canonical discard via PokeZero search!
                    discard_counts = [0] * 6
                    while cpp_game.awaiting_discard and not cpp_game.is_over:
                        act_id, _ = search_single_position(
                            cpp_game,
                            eval_fn,
                            num_worlds=num_worlds,
                            max_considered=max_considered,
                            total_sims=total_sims,
                            add_gumbel=False,
                        )
                        assert 62 <= act_id < 68, f"Expected DiscardOne action, got {act_id}"
                        discard_counts[act_id - 62] += 1
                        cpp_game.apply_rl_action(act_id)
                    pz_move_latencies_ms.append((time.perf_counter() - t0) * 1000.0)
                    spec = "DISCARD:" + ",".join(str(x) for x in discard_counts)
                    dart_resp = bridge.apply(spec)
                else:
                    act_id, _ = search_single_position(
                        cpp_game,
                        eval_fn,
                        num_worlds=num_worlds,
                        max_considered=max_considered,
                        total_sims=total_sims,
                        add_gumbel=False,
                    )
                    pz_move_latencies_ms.append((time.perf_counter() - t0) * 1000.0)
                    if act_id < 0:
                        cpp_game.pass_turn()
                        dart_resp = bridge.apply("PASS")
                    else:
                        spec = cpp_game.describe_rl_action(act_id)
                        cpp_game.apply_rl_action(act_id)
                        dart_resp = bridge.apply(spec)
            else:
                dart_resp = bridge.choose_and_apply(dart_agent)
                cpp_game.apply_canonical_action(dart_resp["action"])

            assert cpp_game.fingerprint() == dart_resp["fp"], (
                f"C++/Dart desync at seed={deck_seed} turn={cpp_game.turn_number}"
            )

        if not dart_resp["isGameOver"]:
            raise RuntimeError(
                f"Game seed={deck_seed} seat={challenger_seat} truncated at guard={guard} without game over"
            )
        score = float(dart_resp["scores"][challenger_seat])
        return {
            "score": score,
            "turns": int(dart_resp["turn"]),
            "stalemate": bool(dart_resp["stalemate"]),
            "latencies_ms": pz_move_latencies_ms,
        }
    finally:
        cpp_game.close()


def _dart_worker_chunk(args: tuple) -> list[tuple[int, dict]]:
    (
        model_path_str,
        device_str,
        use_bf16,
        dart_agent,
        num_worlds,
        max_considered,
        total_sims,
        tasks,  # list of (game_idx, deck_seed, challenger_seat)
    ) = args
    if device_str == "cpu":
        torch.set_num_threads(1)
    device = torch.device(device_str)
    model = load_model_from_path(Path(model_path_str), device)
    eval_fn = make_torch_eval_fn(model, device, use_bf16=use_bf16)

    bridge = DartOpponentBridge()
    results: list[tuple[int, dict]] = []
    try:
        for game_idx, deck_seed, seat in tasks:
            res = _play_single_dart_game(
                bridge,
                eval_fn,
                deck_seed=deck_seed,
                challenger_seat=seat,
                dart_agent=dart_agent,
                num_worlds=num_worlds,
                max_considered=max_considered,
                total_sims=total_sims,
            )
            results.append((game_idx, res))
    finally:
        bridge.close()
    return results


def eval_vs_dart(
    model_path: Path,
    dart_agent: str,
    num_pairs: int = 100,
    seed_base: int = 700000,
    seed_stride: int = 101,
    num_worlds: int = 4,
    max_considered: int = 16,
    total_sims: int = 256,
    device_str: str = "cpu",
    use_bf16: bool = False,
    workers: int = 4,
) -> dict:
    """Runs 2*num_pairs paired seat-swapped games directly against real Dart AI."""
    # Ensure native library is built once in parent before spawning worker processes.
    load_lib()
    tasks = []
    for p in range(num_pairs):
        seed = seed_base + p * seed_stride
        tasks.append((p * 2, seed, 0))
        tasks.append((p * 2 + 1, seed, 1))

    ordered: list[dict | None] = [None] * len(tasks)
    if workers <= 1:
        for idx, res in _dart_worker_chunk(
            (str(model_path), device_str, use_bf16, dart_agent, num_worlds, max_considered, total_sims, tasks)
        ):
            ordered[idx] = res
    else:
        chunks = [tasks[i::workers] for i in range(workers)]
        chunks = [c for c in chunks if c]
        worker_args = [
            (str(model_path), device_str, use_bf16, dart_agent, num_worlds, max_considered, total_sims, ch)
            for ch in chunks
        ]
        mp_ctx = multiprocessing.get_context("spawn")
        with concurrent.futures.ProcessPoolExecutor(
            max_workers=len(chunks), mp_context=mp_ctx
        ) as ex:
            for chunk_res in ex.map(_dart_worker_chunk, worker_args):
                for idx, res in chunk_res:
                    ordered[idx] = res

    scores = np.array([r["score"] for r in ordered], dtype=np.float32)  # type: ignore[index]
    turns = np.array([r["turns"] for r in ordered], dtype=np.int32)  # type: ignore[index]
    stalemates = int(sum(1 for r in ordered if r["stalemate"]))  # type: ignore[index]
    all_lats = [x for r in ordered for x in r["latencies_ms"]]  # type: ignore[index]
    stats = summarize_paired_scores(scores)
    stats["dart_agent"] = dart_agent
    stats["num_worlds"] = num_worlds
    stats["total_sims"] = total_sims
    stats["avg_turns"] = float(turns.mean())
    stats["stalemates"] = stalemates
    if all_lats:
        arr_l = np.asarray(all_lats, dtype=np.float64)
        stats["move_ms_p50"] = float(np.percentile(arr_l, 50))
        stats["move_ms_p95"] = float(np.percentile(arr_l, 95))
    return stats


def eval_elo_ladder(
    checkpoint_paths: list[Path],
    device_str: str = "cuda",
    use_bf16: bool = True,
    num_pairs: int = 50,
    worlds: int = 4,
    max_considered: int = 16,
    sims: int = 128,
) -> dict:
    """Evaluates checkpoints sequentially + against C++ Legacy1Ply & ISMC-320 and fits Bradley-Terry Elo."""
    device = torch.device(device_str if (device_str == "cpu" or torch.cuda.is_available()) else "cpu")
    # Build unique human-readable labels even if multiple checkpoints share a stem (e.g. latest.pt).
    ckpt_labels: list[str] = []
    used_labels: set[str] = {"Legacy1Ply", "ISMC-320"}
    for idx, p in enumerate(checkpoint_paths):
        lbl = p.stem
        if lbl in used_labels:
            lbl = f"{p.parent.name}/{p.stem}"
        if lbl in used_labels:
            lbl = f"{lbl}_{idx}"
        used_labels.add(lbl)
        ckpt_labels.append(lbl)

    names = ["Legacy1Ply", "ISMC-320"] + ckpt_labels
    eval_fns = {}
    for lbl, p in zip(ckpt_labels, checkpoint_paths):
        m = load_model_from_path(p, device)
        eval_fns[lbl] = make_torch_eval_fn(m, device, use_bf16=use_bf16)

    match_records: list[tuple[str, str, float, int]] = []
    details: list[dict] = []

    # 1. Each checkpoint vs Legacy1Ply and vs ISMC-320
    for idx, name in enumerate(ckpt_labels):
        for opp_label, opp_mode, sbase in [("Legacy1Ply", 1, 810000), ("ISMC-320", 2, 820000)]:
            res = run_batched_arena(
                eval_challenger=eval_fns[name],
                num_pairs=num_pairs,
                seed_base=sbase + idx * 1000,
                opponent_mode=opp_mode,
                ismc_rollouts=320,
                ch_worlds=worlds,
                ch_m=max_considered,
                ch_sims=sims,
            )
            st = summarize_paired_scores(res["scores"])
            match_records.append((name, opp_label, float(res["scores"].sum()), int(res["scores"].size)))
            details.append({"challenger": name, "opponent": opp_label, **st})

    # 2. Adjacent checkpoints head-to-head for tight Elo linking
    for i in range(1, len(ckpt_labels)):
        a_name = ckpt_labels[i]
        b_name = ckpt_labels[i - 1]
        res = run_batched_arena(
            eval_challenger=eval_fns[a_name],
            eval_opponent=eval_fns[b_name],
            num_pairs=num_pairs,
            seed_base=830000 + i * 1000,
            opponent_mode=0,
            ch_worlds=worlds,
            ch_m=max_considered,
            ch_sims=sims,
            op_worlds=worlds,
            op_m=max_considered,
            op_sims=sims,
        )
        st = summarize_paired_scores(res["scores"])
        match_records.append((a_name, b_name, float(res["scores"].sum()), int(res["scores"].size)))
        details.append({"challenger": a_name, "opponent": b_name, **st})

    elos = fit_bradley_terry_elo(names, match_records, anchor_name="Legacy1Ply", anchor_elo=1000.0)
    return {"elos": elos, "matches": details}


def benchmark_single_thread_cpu_latency(
    model_path: Path,
    num_positions: int = 24,
    configs: list[tuple[int, int, int]] = [(4, 8, 64), (4, 16, 256)],
) -> dict:
    """Benchmarks full end-to-end move latency (encode + MCTS + N forward passes) on 1 CPU thread."""
    torch.set_num_threads(1)
    model = load_model_from_path(model_path, torch.device("cpu"))
    eval_fn = make_torch_eval_fn(model, torch.device("cpu"), use_bf16=False)

    # Collect diverse mid-game positions
    rng = np.random.default_rng(777)
    games: list[SingleGame] = []
    idx = 0
    while len(games) < num_positions:
        g = SingleGame(seed=91000 + idx * 71)
        idx += 1
        steps = int(rng.integers(6, 30))
        for _ in range(steps):
            if g.is_over:
                break
            mask = g.legal_mask()
            legal = np.where(mask > 0)[0]
            if len(legal) == 0:
                g.pass_turn()
            else:
                g.apply_rl_action(int(rng.choice(legal)))
        if not g.is_over and int(g.legal_mask().sum()) > 1:
            games.append(g)
        else:
            g.close()

    results = {}
    try:
        for D, m, sims in configs:
            lats_ms = []
            # Warmup 2 calls
            for wg in games[:2]:
                search_single_position(wg, eval_fn, num_worlds=D, max_considered=m, total_sims=sims, add_gumbel=False)
            for g in games:
                t0 = time.perf_counter()
                search_single_position(g, eval_fn, num_worlds=D, max_considered=m, total_sims=sims, add_gumbel=False)
                lats_ms.append((time.perf_counter() - t0) * 1000.0)
            arr = np.asarray(lats_ms, dtype=np.float64)
            results[f"D{D}_m{m}_s{sims}"] = {
                "positions": len(games),
                "p50_ms": round(float(np.percentile(arr, 50)), 2),
                "p95_ms": round(float(np.percentile(arr, 95)), 2),
                "mean_ms": round(float(arr.mean()), 2),
            }
    finally:
        for g in games:
            g.close()
    return results


def main() -> None:
    p = argparse.ArgumentParser(description="PokeZero-2P Authoritative Arena Evaluator")
    p.add_argument("--mode", choices=["dart", "ladder", "latency"], required=True)
    p.add_argument("--model", type=str, help="Checkpoint .pt or exported bundle dir")
    p.add_argument("--checkpoints", nargs="*", help="Checkpoints for Elo ladder mode")
    p.add_argument("--dart-agent", choices=["master", "trainer", "legacy", "casual"], default="master")
    p.add_argument("--pairs", type=int, default=100)
    p.add_argument("--worlds", type=int, default=4)
    p.add_argument(
        "--max-considered",
        type=int,
        default=16,
        help="Gumbel Sequential Halving top-m (used when add_gumbel=True; eval mode uses full Root-Pooled PUCT)",
    )
    p.add_argument("--sims", type=int, default=256)
    p.add_argument("--device", type=str, default="cpu")
    p.add_argument("--no-bf16", action="store_true")
    p.add_argument("--workers", type=int, default=4)
    p.add_argument("--out-json", type=str, default=None)
    args = p.parse_args()

    if args.mode == "dart":
        res = eval_vs_dart(
            model_path=Path(args.model),
            dart_agent=args.dart_agent,
            num_pairs=args.pairs,
            num_worlds=args.worlds,
            max_considered=args.max_considered,
            total_sims=args.sims,
            device_str=args.device,
            use_bf16=not args.no_bf16,
            workers=args.workers,
        )
    elif args.mode == "ladder":
        res = eval_elo_ladder(
            checkpoint_paths=[Path(x) for x in (args.checkpoints or [])],
            device_str=args.device,
            use_bf16=not args.no_bf16,
            num_pairs=args.pairs,
            worlds=args.worlds,
            max_considered=args.max_considered,
            sims=args.sims,
        )
    else:
        res = benchmark_single_thread_cpu_latency(model_path=Path(args.model))

    text = json.dumps(res, indent=2)
    print(text, flush=True)
    if args.out_json:
        out_p = Path(args.out_json)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text(text, encoding="utf-8")


if __name__ == "__main__":
    main()
