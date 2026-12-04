"""Gumbel-AlphaZero trainer for PokeZero-2P (optimized for Colab H100, CPU-testable).

Features:
- Vectorized C++/OpenMP Multi-World Gumbel SelfPlayPool feeding batched GPU evals
- Rolling preallocated NumPy ReplayBuffer (zero fragmentation, fast random sampling)
- Policy KL loss strictly weighted by policy_weight (full 128-sim steps only),
  plus 3-class W/D/L value CE + KataGo score_diff & rem_turns auxiliary losses
- AdamW + Linear Warmup + Cosine Decay + Gradient Clipping + EMA weights
- Atomic checkpoint saving/resuming & periodic live C++ Arena vs Legacy1Ply & ISMC-320
"""

from __future__ import annotations

import argparse
import copy
import json
import math
import os
import time
from dataclasses import asdict, dataclass
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

from .cpp_bridge import (
    CARD_FEAT_DIM,
    GLOBAL_DIM,
    NUM_ACTIONS,
    NUM_CARD_SLOTS,
    SelfPlayPool,
    SingleGame,
    run_batched_arena,
)
from .model import ModelConfig, PokeZeroNet, export_fp16_bundle
from .stats import summarize_paired_scores


@dataclass
class TrainConfig:
    out_dir: str = "/data/splendor-pokemon-rl/run_v1"
    device: str = "cuda"
    use_bf16: bool = True
    use_compile: bool = False
    seed: int = 2026

    # Model size
    d_model: int = 128
    n_heads: int = 4
    n_layers: int = 4
    d_ff: int = 256

    # Self-play pool (Playout Cap Randomization + Multi-World Gumbel Sequential Halving)
    num_concurrent_games: int = 512
    fast_worlds: int = 2
    fast_m: int = 4
    fast_sims: int = 32
    full_worlds: int = 4
    full_m: int = 8
    full_sims: int = 128
    full_prob: float = 0.30

    # Training schedule
    total_iterations: int = 60
    games_per_iter: int = 2000
    replay_capacity: int = 800_000
    min_replay_samples: int = 8192
    batch_size: int = 1024
    train_steps_per_iter: int = 400
    lr_max: float = 1.5e-3
    lr_min: float = 1.5e-4
    warmup_steps: int = 600
    weight_decay: float = 1e-4
    grad_clip: float = 1.0
    ema_decay: float = 0.996

    # Loss weights
    policy_loss_weight: float = 1.0
    value_loss_weight: float = 1.5
    score_diff_weight: float = 0.25
    rem_turns_weight: float = 0.15

    # Periodic Arena & Checkpointing
    eval_every: int = 5
    eval_pairs: int = 40  # 80 paired games live telemetry during training
    eval_ch_worlds: int = 4
    eval_ch_m: int = 8
    eval_ch_sims: int = 64
    save_every: int = 5


class ReplayBuffer:
    def __init__(self, capacity: int) -> None:
        self.capacity = capacity
        self.size = 0
        self.pos = 0
        self.obs_global = np.empty((capacity, GLOBAL_DIM), dtype=np.float32)
        self.obs_cards = np.empty((capacity, NUM_CARD_SLOTS, CARD_FEAT_DIM), dtype=np.float32)
        self.legal_mask = np.empty((capacity, NUM_ACTIONS), dtype=np.uint8)
        self.policy_target = np.empty((capacity, NUM_ACTIONS), dtype=np.float32)
        self.policy_weight = np.empty((capacity,), dtype=np.float32)
        self.wdl_target = np.empty((capacity,), dtype=np.int8)
        self.score_diff = np.empty((capacity,), dtype=np.float32)
        self.rem_turns = np.empty((capacity,), dtype=np.float32)

    def add_batch(self, batch: dict[str, np.ndarray]) -> int:
        if not batch:
            return 0
        n = int(batch["wdl_target"].shape[0])
        if n == 0:
            return 0
        if n >= self.capacity:
            # Keep most recent `capacity` items
            sl = slice(n - self.capacity, n)
            self.obs_global[:] = batch["obs_global"][sl]
            self.obs_cards[:] = batch["obs_cards"][sl]
            self.legal_mask[:] = batch["legal_mask"][sl]
            self.policy_target[:] = batch["policy_target"][sl]
            self.policy_weight[:] = batch["policy_weight"][sl]
            self.wdl_target[:] = batch["wdl_target"][sl]
            self.score_diff[:] = batch["score_diff"][sl]
            self.rem_turns[:] = batch["rem_turns"][sl]
            self.size = self.capacity
            self.pos = 0
            return n

        end = self.pos + n
        if end <= self.capacity:
            sl = slice(self.pos, end)
            self.obs_global[sl] = batch["obs_global"]
            self.obs_cards[sl] = batch["obs_cards"]
            self.legal_mask[sl] = batch["legal_mask"]
            self.policy_target[sl] = batch["policy_target"]
            self.policy_weight[sl] = batch["policy_weight"]
            self.wdl_target[sl] = batch["wdl_target"]
            self.score_diff[sl] = batch["score_diff"]
            self.rem_turns[sl] = batch["rem_turns"]
        else:
            first = self.capacity - self.pos
            second = n - first
            self.obs_global[self.pos :] = batch["obs_global"][:first]
            self.obs_global[:second] = batch["obs_global"][first:]
            self.obs_cards[self.pos :] = batch["obs_cards"][:first]
            self.obs_cards[:second] = batch["obs_cards"][first:]
            self.legal_mask[self.pos :] = batch["legal_mask"][:first]
            self.legal_mask[:second] = batch["legal_mask"][first:]
            self.policy_target[self.pos :] = batch["policy_target"][:first]
            self.policy_target[:second] = batch["policy_target"][first:]
            self.policy_weight[self.pos :] = batch["policy_weight"][:first]
            self.policy_weight[:second] = batch["policy_weight"][first:]
            self.wdl_target[self.pos :] = batch["wdl_target"][:first]
            self.wdl_target[:second] = batch["wdl_target"][first:]
            self.score_diff[self.pos :] = batch["score_diff"][:first]
            self.score_diff[:second] = batch["score_diff"][first:]
            self.rem_turns[self.pos :] = batch["rem_turns"][:first]
            self.rem_turns[:second] = batch["rem_turns"][first:]

        self.pos = end % self.capacity
        self.size = min(self.capacity, self.size + n)
        return n

    def sample(self, batch_size: int, rng: np.random.Generator) -> dict[str, np.ndarray]:
        idx = rng.integers(0, self.size, size=batch_size)
        return {
            "obs_global": self.obs_global[idx],
            "obs_cards": self.obs_cards[idx],
            "legal_mask": self.legal_mask[idx],
            "policy_target": self.policy_target[idx],
            "policy_weight": self.policy_weight[idx],
            "wdl_target": self.wdl_target[idx],
            "score_diff": self.score_diff[idx],
            "rem_turns": self.rem_turns[idx],
        }


def make_torch_eval_fn(model: torch.nn.Module, device: torch.device, use_bf16: bool):
    """Wraps a PokeZeroNet for batched inference returning NumPy (logits, value)."""
    use_amp = use_bf16 and device.type == "cuda"

    def _eval(obs_g: np.ndarray, obs_c: np.ndarray, mask: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
        with torch.inference_mode():
            g_t = torch.from_numpy(obs_g).to(device, non_blocking=True)
            c_t = torch.from_numpy(obs_c).to(device, non_blocking=True)
            m_t = torch.from_numpy(mask).to(device, non_blocking=True)
            if use_amp:
                with torch.amp.autocast("cuda", dtype=torch.bfloat16):
                    out = model(g_t, c_t, m_t)
            else:
                out = model(g_t, c_t, m_t)
            logits = out["policy_logits"].float().cpu().numpy()
            values = out["value"].float().cpu().numpy()
            return logits, values

    return _eval


def collect_golden_obs(num_positions: int = 32, seed: int = 4242) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Collects deterministic diverse mid-game 2p positions for export verification."""
    rng = np.random.default_rng(seed)
    gs_list, cs_list, ms_list = [], [], []
    game_idx = 0
    while len(gs_list) < num_positions:
        game = SingleGame(seed=88000 + game_idx * 131)
        game_idx += 1
        target_step = int(rng.integers(4, 36))
        for _ in range(target_step):
            if game.is_over:
                break
            mask = game.legal_mask()
            legal = np.where(mask > 0)[0]
            if len(legal) == 0:
                game.pass_turn()
            else:
                game.apply_rl_action(int(rng.choice(legal)))
        if not game.is_over:
            mask = game.legal_mask()
            if mask.sum() > 0:
                g, c = game.encode_obs(game.current_player)
                gs_list.append(g)
                cs_list.append(c)
                ms_list.append(mask)
        game.close()
    return np.stack(gs_list), np.stack(cs_list), np.stack(ms_list)


def atomic_torch_save(obj: dict, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    torch.save(obj, tmp)
    os.replace(tmp, path)


def update_ema(ema_model: PokeZeroNet, src_model: PokeZeroNet, decay: float) -> None:
    with torch.no_grad():
        for p_ema, p_src in zip(ema_model.parameters(), src_model.parameters()):
            p_ema.mul_(decay).add_(p_src, alpha=1.0 - decay)
        for b_ema, b_src in zip(ema_model.buffers(), src_model.buffers()):
            b_ema.copy_(b_src)


def compute_loss(
    out: dict[str, torch.Tensor],
    batch: dict[str, torch.Tensor],
    cfg: TrainConfig,
) -> tuple[torch.Tensor, dict[str, float]]:
    logits = out["policy_logits"]
    # Legal-masked log_softmax for numerical stability
    legal = batch["legal_mask"] > 0
    masked_logits = logits.masked_fill(~legal, -1e9)
    log_probs = F.log_softmax(masked_logits, dim=-1)
    # Zero out illegal slots before multiplying with target (avoids 0 * -inf = NaN)
    safe_log_probs = torch.where(legal, log_probs, torch.zeros_like(log_probs))
    per_sample_pol = -(batch["policy_target"] * safe_log_probs).sum(dim=-1)
    pw = batch["policy_weight"]
    pw_sum = pw.sum()
    if pw_sum.item() > 0:
        pol_loss = (per_sample_pol * pw).sum() / pw_sum
    else:
        pol_loss = per_sample_pol.mean() * 0.0

    wdl_loss = F.cross_entropy(out["wdl_logits"], batch["wdl_target"].long())
    sd_loss = F.smooth_l1_loss(out["score_diff"], batch["score_diff"])
    rt_loss = F.smooth_l1_loss(out["rem_turns"], batch["rem_turns"])

    total = (
        cfg.policy_loss_weight * pol_loss
        + cfg.value_loss_weight * wdl_loss
        + cfg.score_diff_weight * sd_loss
        + cfg.rem_turns_weight * rt_loss
    )
    metrics = {
        "loss": float(total.item()),
        "pol_loss": float(pol_loss.item()),
        "wdl_loss": float(wdl_loss.item()),
        "sd_loss": float(sd_loss.item()),
        "rt_loss": float(rt_loss.item()),
    }
    return total, metrics


def run_training(cfg: TrainConfig, resume_path: str | None = None) -> dict:
    torch.manual_seed(cfg.seed)
    np.random.seed(cfg.seed)
    rng = np.random.default_rng(cfg.seed)

    device = torch.device(cfg.device if (cfg.device == "cpu" or torch.cuda.is_available()) else "cpu")
    out_dir = Path(cfg.out_dir)
    ckpt_dir = out_dir / "checkpoints"
    ckpt_dir.mkdir(parents=True, exist_ok=True)
    log_path = out_dir / "metrics.jsonl"

    model_cfg = ModelConfig(
        d_model=cfg.d_model,
        n_heads=cfg.n_heads,
        n_layers=cfg.n_layers,
        d_ff=cfg.d_ff,
    )
    model = PokeZeroNet(model_cfg).to(device)
    ema_model = copy.deepcopy(model).eval()
    for p in ema_model.parameters():
        p.requires_grad_(False)

    optimizer = torch.optim.AdamW(
        model.parameters(),
        lr=cfg.lr_max,
        weight_decay=cfg.weight_decay,
    )

    start_iter = 1
    global_step = 0
    total_games_so_far = 0

    if resume_path:
        # Note: checkpoints store model, EMA, optimizer, and step/iteration counters (not the
        # multi-GB replay buffer); on resume, self-play refills a fresh on-policy replay buffer
        # cleanly before stepping once `min_replay_samples` is reached.
        ckpt = torch.load(resume_path, map_location=device, weights_only=False)
        model.load_state_dict(ckpt["model_state_dict"])
        ema_model.load_state_dict(ckpt["ema_state_dict"])
        optimizer.load_state_dict(ckpt["optimizer_state_dict"])
        start_iter = int(ckpt["iteration"]) + 1
        global_step = int(ckpt["global_step"])
        total_games_so_far = int(ckpt.get("total_games", 0))
        print(f"[resume] Loaded {resume_path} -> starting at iter {start_iter}, step {global_step}", flush=True)

    infer_model: torch.nn.Module = ema_model
    train_model: torch.nn.Module = model
    if cfg.use_compile and device.type == "cuda":
        infer_model = torch.compile(ema_model)
        train_model = torch.compile(model)

    total_train_steps = cfg.total_iterations * cfg.train_steps_per_iter

    def get_lr(step: int) -> float:
        if step < cfg.warmup_steps:
            return cfg.lr_max * float(step + 1) / float(max(1, cfg.warmup_steps))
        prog = min(1.0, float(step - cfg.warmup_steps) / float(max(1, total_train_steps - cfg.warmup_steps)))
        return cfg.lr_min + 0.5 * (cfg.lr_max - cfg.lr_min) * (1.0 + math.cos(math.pi * prog))

    replay = ReplayBuffer(cfg.replay_capacity)
    pool = SelfPlayPool(
        num_games=cfg.num_concurrent_games,
        base_seed=cfg.seed * 10000 + start_iter * 1000,
        fast_worlds=cfg.fast_worlds,
        fast_m=cfg.fast_m,
        fast_sims=cfg.fast_sims,
        full_worlds=cfg.full_worlds,
        full_m=cfg.full_m,
        full_sims=cfg.full_sims,
        full_prob=cfg.full_prob,
    )

    print(
        f"[PokeZero-2P] device={device} bf16={cfg.use_bf16 and device.type == 'cuda'} "
        f"params={model.count_parameters():,} games/iter={cfg.games_per_iter} "
        f"iters={start_iter}..{cfg.total_iterations}",
        flush=True,
    )

    last_summary: dict = {}
    t_start_all = time.perf_counter()

    try:
        for it in range(start_iter, cfg.total_iterations + 1):
            t_sp0 = time.perf_counter()
            ema_model.eval()
            eval_fn = make_torch_eval_fn(infer_model, device, cfg.use_bf16)

            games_before, turns_before, stale_before = pool.stats()
            target_games = games_before + cfg.games_per_iter
            leaf_evals = 0
            batches_run = 0
            new_samples = 0

            while True:
                g_b, c_b, m_b = pool.step_collect()
                if g_b.shape[0] == 0:
                    break
                logits, values = eval_fn(g_b, c_b, m_b)
                pool.step_apply(logits, values)
                leaf_evals += int(g_b.shape[0])
                batches_run += 1

                if pool.completed_count() >= 4096:
                    new_samples += replay.add_batch(pool.drain_samples(65536))
                games_now, _, _ = pool.stats()
                if games_now >= target_games:
                    break

            new_samples += replay.add_batch(pool.drain_samples(131072))
            games_after, turns_after, stale_after = pool.stats()
            it_games = games_after - games_before
            it_turns = (turns_after - turns_before) / max(1, it_games)
            it_stale = stale_after - stale_before
            total_games_so_far += it_games
            t_sp = time.perf_counter() - t_sp0
            evals_per_sec = leaf_evals / max(1e-6, t_sp)

            # ---- Gradient Updates ----
            t_tr0 = time.perf_counter()
            agg = {"loss": 0.0, "pol_loss": 0.0, "wdl_loss": 0.0, "sd_loss": 0.0, "rt_loss": 0.0}
            steps_done = 0
            if replay.size >= cfg.min_replay_samples:
                model.train()
                use_amp = cfg.use_bf16 and device.type == "cuda"
                for _ in range(cfg.train_steps_per_iter):
                    lr = get_lr(global_step)
                    for pg in optimizer.param_groups:
                        pg["lr"] = lr

                    b_np = replay.sample(cfg.batch_size, rng)
                    b_t = {
                        k: torch.from_numpy(v).to(device, non_blocking=True)
                        for k, v in b_np.items()
                    }
                    optimizer.zero_grad(set_to_none=True)
                    if use_amp:
                        with torch.amp.autocast("cuda", dtype=torch.bfloat16):
                            out = train_model(b_t["obs_global"], b_t["obs_cards"], b_t["legal_mask"])
                            loss, m = compute_loss(out, b_t, cfg)
                    else:
                        out = train_model(b_t["obs_global"], b_t["obs_cards"], b_t["legal_mask"])
                        loss, m = compute_loss(out, b_t, cfg)

                    loss.backward()
                    torch.nn.utils.clip_grad_norm_(model.parameters(), cfg.grad_clip)
                    optimizer.step()
                    update_ema(ema_model, model, cfg.ema_decay)

                    for k, v in m.items():
                        agg[k] += v
                    global_step += 1
                    steps_done += 1

                for k in agg:
                    agg[k] /= max(1, steps_done)
            t_tr = time.perf_counter() - t_tr0

            rec: dict = {
                "iter": it,
                "global_step": global_step,
                "total_games": total_games_so_far,
                "iter_games": it_games,
                "avg_turns": round(it_turns, 2),
                "stalemates": it_stale,
                "replay_size": replay.size,
                "new_samples": new_samples,
                "leaf_evals": leaf_evals,
                "evals_per_sec": round(evals_per_sec, 1),
                "sp_sec": round(t_sp, 2),
                "tr_sec": round(t_tr, 2),
                "lr": round(get_lr(global_step), 6),
                **{k: round(v, 4) for k, v in agg.items()},
                "elapsed_min": round((time.perf_counter() - t_start_all) / 60.0, 2),
            }

            # ---- Periodic Live Arena Evaluation (C++ Legacy1Ply & ISMC-320) ----
            if cfg.eval_every > 0 and (it % cfg.eval_every == 0 or it == cfg.total_iterations):
                t_ev0 = time.perf_counter()
                ema_model.eval()
                eval_fn = make_torch_eval_fn(infer_model, device, cfg.use_bf16)
                res_leg = run_batched_arena(
                    eval_challenger=eval_fn,
                    num_pairs=cfg.eval_pairs,
                    seed_base=500000,
                    opponent_mode=1,  # Legacy1Ply
                    ch_worlds=cfg.eval_ch_worlds,
                    ch_m=cfg.eval_ch_m,
                    ch_sims=cfg.eval_ch_sims,
                )
                s_leg = summarize_paired_scores(res_leg["scores"])

                res_ismc = run_batched_arena(
                    eval_challenger=eval_fn,
                    num_pairs=cfg.eval_pairs,
                    seed_base=600000,
                    opponent_mode=2,  # C++ ISMC-320
                    ismc_rollouts=320,
                    ch_worlds=cfg.eval_ch_worlds,
                    ch_m=cfg.eval_ch_m,
                    ch_sims=cfg.eval_ch_sims,
                )
                s_ismc = summarize_paired_scores(res_ismc["scores"])
                rec["arena_vs_legacy"] = round(s_leg["win_rate"] * 100.0, 1)
                rec["arena_vs_legacy_ci95"] = [round(s_leg["ci95_low"] * 100.0, 1), round(s_leg["ci95_high"] * 100.0, 1)]
                rec["arena_vs_ismc320"] = round(s_ismc["win_rate"] * 100.0, 1)
                rec["arena_vs_ismc320_ci95"] = [round(s_ismc["ci95_low"] * 100.0, 1), round(s_ismc["ci95_high"] * 100.0, 1)]
                rec["eval_sec"] = round(time.perf_counter() - t_ev0, 2)

            # ---- Periodic Checkpointing ----
            if cfg.save_every > 0 and (it % cfg.save_every == 0 or it == cfg.total_iterations):
                ckpt_payload = {
                    "iteration": it,
                    "global_step": global_step,
                    "total_games": total_games_so_far,
                    "train_config": asdict(cfg),
                    "model_config": asdict(model_cfg),
                    "model_state_dict": model.state_dict(),
                    "ema_state_dict": ema_model.state_dict(),
                    "optimizer_state_dict": optimizer.state_dict(),
                }
                atomic_torch_save(ckpt_payload, ckpt_dir / f"gen_{it:03d}.pt")
                atomic_torch_save(ckpt_payload, ckpt_dir / "latest.pt")

            with log_path.open("a", encoding="utf-8") as f:
                f.write(json.dumps(rec) + "\n")

            arena_str = ""
            if "arena_vs_ismc320" in rec:
                arena_str = (
                    f" | Arena({cfg.eval_ch_sims}sim): vsLegacy={rec['arena_vs_legacy']}% "
                    f"vsISMC320={rec['arena_vs_ismc320']}% ({rec['eval_sec']}s)"
                )
            print(
                f"[iter {it:03d}/{cfg.total_iterations}] games={total_games_so_far} "
                f"({evals_per_sec:,.0f} eval/s, sp={t_sp:.1f}s tr={t_tr:.1f}s) "
                f"loss={agg['loss']:.3f} (pol={agg['pol_loss']:.3f} wdl={agg['wdl_loss']:.3f}) "
                f"buf={replay.size:,} turns={it_turns:.1f}{arena_str}",
                flush=True,
            )
            last_summary = rec

        # Final FP16 mobile bundle export
        golden = collect_golden_obs(num_positions=32)
        manifest = export_fp16_bundle(ema_model, out_dir / "export", golden_obs=golden)
        last_summary["export_manifest"] = {
            "param_count": manifest["param_count"],
            "fp16_bytes": manifest["fp16_bytes"],
            "max_fp16_logit_err": manifest["max_fp16_logit_err"],
            "max_fp16_value_err": manifest["max_fp16_value_err"],
            "onnx_exported": manifest["onnx_exported"],
        }
        print(
            f"[export] Done -> {out_dir / 'export'} "
            f"({manifest['fp16_bytes'] / 1024:.1f} KB FP16, "
            f"max_logit_err={manifest['max_fp16_logit_err']:.2e}, "
            f"max_val_err={manifest['max_fp16_value_err']:.2e})",
            flush=True,
        )
        return last_summary
    finally:
        pool.close()


def parse_args() -> tuple[TrainConfig, str | None]:
    p = argparse.ArgumentParser(description="Train PokeZero-2P Gumbel-AlphaZero")
    p.add_argument("--out-dir", type=str, default="/data/splendor-pokemon-rl/run_v1")
    p.add_argument("--device", type=str, default="cuda")
    p.add_argument("--no-bf16", action="store_true")
    p.add_argument("--compile", action="store_true")
    p.add_argument("--seed", type=int, default=2026)
    p.add_argument("--num-games", type=int, default=512)
    p.add_argument("--iters", type=int, default=60)
    p.add_argument("--games-per-iter", type=int, default=2000)
    p.add_argument("--replay-capacity", type=int, default=800_000)
    p.add_argument("--min-replay", type=int, default=8192)
    p.add_argument("--batch-size", type=int, default=1024)
    p.add_argument("--train-steps", type=int, default=400)
    p.add_argument("--lr-max", type=float, default=1.5e-3)
    p.add_argument("--lr-min", type=float, default=1.5e-4)
    p.add_argument("--eval-every", type=int, default=5)
    p.add_argument("--eval-pairs", type=int, default=40)
    p.add_argument("--eval-sims", type=int, default=64)
    p.add_argument("--save-every", type=int, default=5)
    p.add_argument("--resume", type=str, default=None)
    args = p.parse_args()

    cfg = TrainConfig(
        out_dir=args.out_dir,
        device=args.device,
        use_bf16=not args.no_bf16,
        use_compile=args.compile,
        seed=args.seed,
        num_concurrent_games=args.num_games,
        total_iterations=args.iters,
        games_per_iter=args.games_per_iter,
        replay_capacity=args.replay_capacity,
        min_replay_samples=args.min_replay,
        batch_size=args.batch_size,
        train_steps_per_iter=args.train_steps,
        lr_max=args.lr_max,
        lr_min=args.lr_min,
        eval_every=args.eval_every,
        eval_pairs=args.eval_pairs,
        eval_ch_sims=args.eval_sims,
        save_every=args.save_every,
    )
    return cfg, args.resume


if __name__ == "__main__":
    cfg, resume = parse_args()
    run_training(cfg, resume_path=resume)
