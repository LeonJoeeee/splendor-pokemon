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
    generate_ismc_warmstart,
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
    dropout: float = 0.10

    # Optional Stage-0 fair ISMC supervised warm-start (0 = disabled / pure scratch)
    warmstart_games: int = 0
    warmstart_rollouts: int = 160
    warmstart_epochs: int = 3
    warmstart_subsample: float = 0.35

    # Self-play pool (KataGo Playout Cap Randomization: only full-search steps enter replay!)
    num_concurrent_games: int = 1024
    fast_worlds: int = 1
    fast_m: int = 4
    fast_sims: int = 24
    full_worlds: int = 2
    full_m: int = 8
    full_sims: int = 128
    full_prob: float = 0.25

    # Training schedule (~1.2x fresh full-search sample reuse -> zero value memorization!)
    total_iterations: int = 100
    games_per_iter: int = 2000
    replay_capacity: int = 600_000
    min_replay_samples: int = 8192
    batch_size: int = 1024
    train_steps_per_iter: int = 36
    lr_max: float = 5e-4
    lr_min: float = 5e-5
    warmup_steps: int = 200
    weight_decay: float = 2e-3
    value_label_smoothing: float = 0.08
    grad_clip: float = 1.0
    ema_decay: float = 0.990

    # Loss weights (KataGo balance: lower noisy 1-bit WDL weight, richer score_diff margin)
    policy_loss_weight: float = 1.0
    value_loss_weight: float = 0.40
    score_diff_weight: float = 0.40
    rem_turns_weight: float = 0.15

    # Periodic Arena & Checkpointing
    eval_every: int = 5
    eval_pairs: int = 40  # 80 paired games live telemetry during training
    eval_ch_worlds: int = 2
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

    wdl_loss = F.cross_entropy(
        out["wdl_logits"],
        batch["wdl_target"].long(),
        label_smoothing=cfg.value_label_smoothing,
    )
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
    if not (0.0 < cfg.full_prob <= 1.0):
        raise ValueError(f"full_prob must be in (0, 1] since only full-search steps enter replay; got {cfg.full_prob}")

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
        dropout=cfg.dropout,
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
        for pg in optimizer.param_groups:
            pg["weight_decay"] = cfg.weight_decay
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
        f"iters={start_iter}..{cfg.total_iterations} "
        f"(fast={cfg.fast_worlds}x{cfg.fast_sims // max(1, cfg.fast_worlds)}, "
        f"full={cfg.full_worlds}x{cfg.full_sims // max(1, cfg.full_worlds)})",
        flush=True,
    )

    # Optional Stage-0 fair ISMC supervised warm-start (skipped on --resume)
    if not resume_path and cfg.warmstart_games > 0:
        t_ws0 = time.perf_counter()
        print(
            f"[warmstart] Generating {cfg.warmstart_games} fair ISMC-{cfg.warmstart_rollouts} games...",
            flush=True,
        )
        ws_data = generate_ismc_warmstart(
            num_games=cfg.warmstart_games,
            seed_base=cfg.seed * 777 + 12345,
            rollouts=cfg.warmstart_rollouts,
        )
        n_ws = int(ws_data["wdl_target"].shape[0]) if ws_data else 0
        t_gen = time.perf_counter() - t_ws0
        print(
            f"[warmstart] Generated {n_ws:,} samples in {t_gen:.1f}s; running {cfg.warmstart_epochs} supervised epochs...",
            flush=True,
        )
        # Contiguous tail split -> hold-out validation set; subsample training frames to match
        # Stage-1 uncorrelated frame density and keep best combined unseen-val (pol + 1.5*wdl) epoch!
        val_n = min(4096, max(1, n_ws // 10))
        split = max(1, n_ws - val_n)
        tr_all = np.arange(0, split, dtype=np.int64)
        if 0.0 < cfg.warmstart_subsample < 1.0 and len(tr_all) > cfg.batch_size:
            keep_n = max(cfg.batch_size, int(len(tr_all) * cfg.warmstart_subsample))
            tr_idx = rng.choice(tr_all, size=keep_n, replace=False)
        else:
            tr_idx = tr_all
        val_idx = np.arange(split, n_ws, dtype=np.int64)

        use_amp = cfg.use_bf16 and device.type == "cuda"
        ws_opt = torch.optim.AdamW(model.parameters(), lr=6e-4, weight_decay=cfg.weight_decay)
        vm: dict[str, float] = {"pol_loss": float("nan"), "wdl_loss": float("nan"), "sd_loss": float("nan")}
        raw_val_wdl = float("nan")
        best_val_score = float("inf")
        best_ws_state: dict | None = None
        best_vm = vm
        best_raw_val_wdl = raw_val_wdl
        if n_ws > 0:
            for ep in range(1, cfg.warmstart_epochs + 1):
                model.train()
                ep_perm = rng.permutation(tr_idx)
                for start in range(0, len(ep_perm), cfg.batch_size):
                    bi = ep_perm[start : start + cfg.batch_size]
                    if len(bi) == 0:
                        continue
                    b_t = {k: torch.from_numpy(v[bi]).to(device, non_blocking=True) for k, v in ws_data.items()}
                    ws_opt.zero_grad(set_to_none=True)
                    if use_amp:
                        with torch.amp.autocast("cuda", dtype=torch.bfloat16):
                            out = train_model(b_t["obs_global"], b_t["obs_cards"], b_t["legal_mask"])
                            loss, _ = compute_loss(out, b_t, cfg)
                    else:
                        out = train_model(b_t["obs_global"], b_t["obs_cards"], b_t["legal_mask"])
                        loss, _ = compute_loss(out, b_t, cfg)
                    loss.backward()
                    torch.nn.utils.clip_grad_norm_(model.parameters(), cfg.grad_clip)
                    ws_opt.step()

                model.eval()
                with torch.inference_mode():
                    vb = {k: torch.from_numpy(v[val_idx]).to(device) for k, v in ws_data.items()}
                    vout = model(vb["obs_global"], vb["obs_cards"], vb["legal_mask"])
                    raw_val_wdl = float(F.cross_entropy(vout["wdl_logits"], vb["wdl_target"].long()).item())
                    _, vm = compute_loss(vout, vb, cfg)
                val_score = vm["pol_loss"] + 1.5 * raw_val_wdl
                if val_score < best_val_score:
                    best_val_score = val_score
                    best_ws_state = {k: v.detach().cpu().clone() for k, v in model.state_dict().items()}
                    best_vm = dict(vm)
                    best_raw_val_wdl = raw_val_wdl
                print(
                    f"[warmstart ep {ep}/{cfg.warmstart_epochs}] val_pol={vm['pol_loss']:.3f} "
                    f"val_wdl_raw={raw_val_wdl:.3f} val_sd={vm['sd_loss']:.3f}",
                    flush=True,
                )
        if best_ws_state is not None:
            model.load_state_dict({k: v.to(device) for k, v in best_ws_state.items()})
            vm = best_vm
            raw_val_wdl = best_raw_val_wdl

        ema_model.load_state_dict(model.state_dict())
        # Keep Stage-1 replay buffer 100% pure on-policy Gumbel self-play (no lingering ISMC imitation targets).
        atomic_torch_save(
            {
                "iteration": 0,
                "global_step": 0,
                "total_games": 0,
                "train_config": asdict(cfg),
                "model_config": asdict(model_cfg),
                "model_state_dict": model.state_dict(),
                "ema_state_dict": ema_model.state_dict(),
                "optimizer_state_dict": optimizer.state_dict(),
            },
            ckpt_dir / "gen_000_warmstart.pt",
        )
        # Immediate baseline Arena telemetry right after Stage-0 warm-start!
        ws_rec: dict = {
            "iter": 0,
            "stage": "warmstart",
            "warmstart_games": cfg.warmstart_games,
            "warmstart_samples": n_ws,
            "val_pol_ce": round(vm["pol_loss"], 4) if math.isfinite(vm["pol_loss"]) else None,
            "val_wdl_ce": round(raw_val_wdl, 4) if math.isfinite(raw_val_wdl) else None,
        }
        if cfg.eval_every > 0 and cfg.eval_pairs > 0:
            ema_model.eval()
            ws_eval_fn = make_torch_eval_fn(infer_model, device, cfg.use_bf16)
            r_leg = run_batched_arena(
                eval_challenger=ws_eval_fn,
                num_pairs=cfg.eval_pairs,
                seed_base=500000,
                opponent_mode=1,
                ch_worlds=cfg.eval_ch_worlds,
                ch_m=cfg.eval_ch_m,
                ch_sims=cfg.eval_ch_sims,
            )
            r_ismc = run_batched_arena(
                eval_challenger=ws_eval_fn,
                num_pairs=cfg.eval_pairs,
                seed_base=600000,
                opponent_mode=2,
                ismc_rollouts=320,
                ch_worlds=cfg.eval_ch_worlds,
                ch_m=cfg.eval_ch_m,
                ch_sims=cfg.eval_ch_sims,
            )
            sl = summarize_paired_scores(r_leg["scores"])
            si = summarize_paired_scores(r_ismc["scores"])
            ws_rec["arena_vs_legacy"] = round(sl["win_rate"] * 100.0, 1)
            ws_rec["arena_vs_legacy_ci95"] = [round(sl["ci95_low"] * 100.0, 1), round(sl["ci95_high"] * 100.0, 1)]
            ws_rec["arena_vs_ismc320"] = round(si["win_rate"] * 100.0, 1)
            ws_rec["arena_vs_ismc320_ci95"] = [round(si["ci95_low"] * 100.0, 1), round(si["ci95_high"] * 100.0, 1)]
            print(
                f"[warmstart Arena({cfg.eval_ch_sims}sim)] vsLegacy={sl['win_rate']*100:.1f}% "
                f"vsISMC320={si['win_rate']*100:.1f}% (total warmstart {time.perf_counter()-t_ws0:.1f}s)",
                flush=True,
            )
        ws_rec["elapsed_sec"] = round(time.perf_counter() - t_ws0, 2)
        with log_path.open("a", encoding="utf-8") as f:
            f.write(json.dumps(ws_rec) + "\n")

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

            fresh_chunks: list[dict[str, np.ndarray]] = []
            while True:
                g_b, c_b, m_b = pool.step_collect()
                if g_b.shape[0] == 0:
                    break
                logits, values = eval_fn(g_b, c_b, m_b)
                pool.step_apply(logits, values)
                leaf_evals += int(g_b.shape[0])
                batches_run += 1

                if pool.completed_count() >= 4096:
                    dr = pool.drain_samples(65536)
                    if dr:
                        fresh_chunks.append(dr)
                games_now, _, _ = pool.stats()
                if games_now >= target_games:
                    break

            dr_tail = pool.drain_samples(131072)
            if dr_tail:
                fresh_chunks.append(dr_tail)

            # Evaluate true OUT-OF-SAMPLE fresh_wdl_ce & fresh_pol_ce BEFORE training on new_samples!
            fresh_wdl_ce = float("nan")
            fresh_pol_ce = float("nan")
            if fresh_chunks:
                fresh_all = {
                    k: np.concatenate([ch[k] for ch in fresh_chunks], axis=0)
                    for k in fresh_chunks[0]
                }
                eval_n = min(2048, int(fresh_all["wdl_target"].shape[0]))
                eval_idx = rng.choice(int(fresh_all["wdl_target"].shape[0]), size=eval_n, replace=False)
                ema_model.eval()
                with torch.inference_mode():
                    fb = {k: torch.from_numpy(v[eval_idx]).to(device) for k, v in fresh_all.items()}
                    fout = ema_model(fb["obs_global"], fb["obs_cards"], fb["legal_mask"])
                    # Unsmoothed raw out-of-sample WDL cross-entropy for honest calibration tracking!
                    fresh_wdl_ce = float(F.cross_entropy(fout["wdl_logits"], fb["wdl_target"].long()).item())
                    _, fm = compute_loss(fout, fb, cfg)
                    fresh_pol_ce = fm["pol_loss"]
                new_samples = replay.add_batch(fresh_all)
            else:
                new_samples = 0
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
                "fresh_wdl_ce": round(fresh_wdl_ce, 4) if math.isfinite(fresh_wdl_ce) else None,
                "fresh_pol_ce": round(fresh_pol_ce, 4) if math.isfinite(fresh_pol_ce) else None,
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
                f"loss={agg['loss']:.3f} (pol={agg['pol_loss']:.3f} wdl={agg['wdl_loss']:.3f} "
                f"fresh_wdl={fresh_wdl_ce:.3f} fresh_pol={fresh_pol_ce:.3f}) "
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
    p.add_argument("--dropout", type=float, default=0.10)
    p.add_argument("--warmstart-games", type=int, default=0)
    p.add_argument("--warmstart-rollouts", type=int, default=160)
    p.add_argument("--warmstart-epochs", type=int, default=3)
    p.add_argument("--warmstart-subsample", type=float, default=0.35)
    p.add_argument("--num-games", type=int, default=1024)
    p.add_argument("--fast-worlds", type=int, default=1)
    p.add_argument("--fast-sims", type=int, default=24)
    p.add_argument("--full-worlds", type=int, default=2)
    p.add_argument("--full-sims", type=int, default=128)
    p.add_argument("--full-prob", type=float, default=0.25)
    p.add_argument("--iters", type=int, default=100)
    p.add_argument("--games-per-iter", type=int, default=2000)
    p.add_argument("--replay-capacity", type=int, default=600_000)
    p.add_argument("--min-replay", type=int, default=8192)
    p.add_argument("--batch-size", type=int, default=1024)
    p.add_argument("--train-steps", type=int, default=36)
    p.add_argument("--lr-max", type=float, default=5e-4)
    p.add_argument("--lr-min", type=float, default=5e-5)
    p.add_argument("--weight-decay", type=float, default=2e-3)
    p.add_argument("--value-weight", type=float, default=0.40)
    p.add_argument("--score-diff-weight", type=float, default=0.40)
    p.add_argument("--value-label-smoothing", type=float, default=0.08)
    p.add_argument("--eval-every", type=int, default=5)
    p.add_argument("--eval-pairs", type=int, default=40)
    p.add_argument("--eval-worlds", type=int, default=2)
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
        dropout=args.dropout,
        warmstart_games=args.warmstart_games,
        warmstart_rollouts=args.warmstart_rollouts,
        warmstart_epochs=args.warmstart_epochs,
        warmstart_subsample=args.warmstart_subsample,
        num_concurrent_games=args.num_games,
        fast_worlds=args.fast_worlds,
        fast_sims=args.fast_sims,
        full_worlds=args.full_worlds,
        full_sims=args.full_sims,
        full_prob=args.full_prob,
        total_iterations=args.iters,
        games_per_iter=args.games_per_iter,
        replay_capacity=args.replay_capacity,
        min_replay_samples=args.min_replay,
        batch_size=args.batch_size,
        train_steps_per_iter=args.train_steps,
        lr_max=args.lr_max,
        lr_min=args.lr_min,
        weight_decay=args.weight_decay,
        value_loss_weight=args.value_weight,
        score_diff_weight=args.score_diff_weight,
        value_label_smoothing=args.value_label_smoothing,
        eval_every=args.eval_every,
        eval_pairs=args.eval_pairs,
        eval_ch_worlds=args.eval_worlds,
        eval_ch_sims=args.eval_sims,
        save_every=args.save_every,
    )
    return cfg, args.resume


if __name__ == "__main__":
    cfg, resume = parse_args()
    run_training(cfg, resume_path=resume)
