"""Slice B verification tests (strictly CPU-only — zero leonserver GPU usage).

Verifies:
1. PokeZeroNet exact 497,664x slot-group permutation equivariance & value invariance.
2. Multi-World Gumbel-MCTS fixed-seed blind-reserve & hidden-deck invariance.
3. End-to-end CPU smoke training: SelfPlayPool -> ReplayBuffer -> gradient updates ->
   checkpoint save/resume -> FP16 binary export roundtrip (< 1e-3 error).
4. Batched ArenaPool paired evaluation vs C++ Legacy1Ply & ISMC-320 + paired bootstrap CI.
"""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
import torch

TRAIN_ROOT = Path(__file__).resolve().parents[1]
if str(TRAIN_ROOT) not in sys.path:
    sys.path.insert(0, str(TRAIN_ROOT))

from pokezero.cpp_bridge import (  # noqa: E402
    NUM_ACTIONS,
    SingleGame,
    run_batched_arena,
    search_single_position,
)
from pokezero.model import PokeZeroNet, load_fp16_bundle  # noqa: E402
from pokezero.stats import fit_bradley_terry_elo, summarize_paired_scores  # noqa: E402
from pokezero.trainer import (  # noqa: E402
    TrainConfig,
    make_torch_eval_fn,
    run_training,
)


def test_model_slot_permutation_equivariance() -> None:
    torch.manual_seed(7)
    model = PokeZeroNet().eval()
    assert 500_000 < model.count_parameters() < 800_000

    # Generate a non-trivial mid-game state with board + reserved cards
    game = SingleGame(seed=1234)
    rng = np.random.default_rng(1234)
    for _ in range(14):
        if game.is_over:
            break
        mask = game.legal_mask()
        legal = np.where(mask > 0)[0]
        game.apply_rl_action(int(rng.choice(legal)))
    g, c = game.encode_obs(game.current_player)
    mask = game.legal_mask()
    game.close()

    # Build a random within-group permutation over tier1[0..3], tier2[0..3],
    # tier3[0..3], my_res[14..16], opp_res[17..19].
    p_t1 = [2, 0, 3, 1]
    p_t2 = [3, 1, 0, 2]
    p_t3 = [1, 3, 2, 0]
    p_mr = [2, 0, 1]
    p_or = [1, 2, 0]

    card_perm = (
        p_t1
        + [4 + i for i in p_t2]
        + [8 + i for i in p_t3]
        + [12, 13]
        + [14 + i for i in p_mr]
        + [17 + i for i in p_or]
    )

    # Matching action permutation:
    # Buy(0..13): board_perm[0..13]; BuyRes(14..16): 14+p_mr;
    # ResBoard(17..28): 17 + board_perm[0..11];
    # NonSlot(29..67): unchanged;
    # EvolveBoard(68..75): 68 + [p_t2, 4+p_t3]; EvolveRes(76..78): 76+p_mr; EndTurn(79): 79
    act_perm = (
        card_perm[:14]
        + [14 + i for i in p_mr]
        + [17 + i for i in card_perm[:12]]
        + list(range(29, 68))
        + [68 + i for i in p_t2]
        + [72 + i for i in p_t3]
        + [76 + i for i in p_mr]
        + [79]
    )

    c_perm = c[card_perm]
    m_perm = mask[act_perm]

    with torch.inference_mode():
        out1 = model(
            torch.from_numpy(g[None]),
            torch.from_numpy(c[None]),
            torch.from_numpy(mask[None]),
        )
        out2 = model(
            torch.from_numpy(g[None]),
            torch.from_numpy(c_perm[None]),
            torch.from_numpy(m_perm[None]),
        )

    # Value & auxiliary predictions must be strictly invariant!
    assert abs(float(out1["value"].item() - out2["value"].item())) < 1e-5
    assert abs(float(out1["score_diff"].item() - out2["score_diff"].item())) < 1e-5
    assert abs(float(out1["rem_turns"].item() - out2["rem_turns"].item())) < 1e-5

    # Legal policy logits must permute equivariantly!
    l1_perm = out1["policy_logits"][0].numpy()[act_perm]
    l2 = out2["policy_logits"][0].numpy()
    valid = m_perm > 0
    max_diff = float(np.max(np.abs(l1_perm[valid] - l2[valid])))
    assert max_diff < 1e-4, f"Equivariance violation: max_diff={max_diff}"


def test_mcts_strict_blind_reserve_invariance() -> None:
    torch.manual_seed(99)
    model = PokeZeroNet().eval()
    eval_fn = make_torch_eval_fn(model, torch.device("cpu"), use_bf16=False)

    # Create game where P0 makes a real blind reserve from tier2 (action 30)
    g1 = SingleGame(seed=5555)
    g1.apply_rl_action(30)  # P0 blind reserves tier2 deck top -> now P1's turn!
    assert g1.current_player == 1

    g2 = g1.clone()
    assert g2.mutate_hidden_for_test(opp_idx=0) is True
    # Confirm authoritative fingerprints actually differ!
    assert g1.fingerprint() != g2.fingerprint()

    # Deterministic multi-world Gumbel-MCTS must return IDENTICAL action and improved policy!
    act1, pi1 = search_single_position(
        g1, eval_fn, num_worlds=4, max_considered=8, total_sims=64, add_gumbel=False
    )
    act2, pi2 = search_single_position(
        g2, eval_fn, num_worlds=4, max_considered=8, total_sims=64, add_gumbel=False
    )
    assert act1 == act2
    assert float(np.max(np.abs(pi1 - pi2))) < 1e-6
    assert abs(float(pi1.sum()) - 1.0) < 1e-5
    g1.close()
    g2.close()


def test_smoke_training_resume_and_fp16_export(tmp_path: Path) -> None:
    torch.set_num_threads(4)
    out_dir = tmp_path / "smoke_run"
    cfg = TrainConfig(
        out_dir=str(out_dir),
        device="cpu",
        use_bf16=False,
        use_compile=False,
        seed=101,
        dropout=0.10,
        warmstart_games=4,
        warmstart_rollouts=16,
        warmstart_epochs=1,
        num_concurrent_games=8,
        fast_worlds=2,
        fast_m=2,
        fast_sims=4,
        full_worlds=2,
        full_m=4,
        full_sims=16,
        full_prob=0.50,
        total_iterations=1,
        games_per_iter=4,
        replay_capacity=20000,
        min_replay_samples=32,
        batch_size=32,
        train_steps_per_iter=4,
        eval_every=1,
        eval_pairs=1,
        eval_ch_worlds=2,
        eval_ch_m=2,
        eval_ch_sims=4,
        save_every=1,
    )
    summary = run_training(cfg)
    assert summary["total_games"] >= 4
    assert np.isfinite(summary["loss"])
    assert np.isfinite(summary["pol_loss"])
    assert np.isfinite(summary["wdl_loss"])
    assert summary["fresh_wdl_ce"] is not None and np.isfinite(summary["fresh_wdl_ce"])
    assert summary["fresh_pol_ce"] is not None and np.isfinite(summary["fresh_pol_ce"])
    assert (out_dir / "checkpoints" / "gen_000_warmstart.pt").exists()
    assert "arena_vs_legacy" in summary
    assert "arena_vs_ismc320" in summary

    # Verify KataGo Playout Cap Randomization: only full-search steps enter replay (no unforced policy_weight==0)!
    from pokezero.cpp_bridge import SelfPlayPool
    sp_pool = SelfPlayPool(num_games=4, base_seed=31415, fast_worlds=1, fast_m=2, fast_sims=2, full_worlds=1, full_m=2, full_sims=4, full_prob=0.25)
    try:
        while sp_pool.stats()[0] < 4:
            g_b, c_b, m_b = sp_pool.step_collect()
            sp_pool.step_apply(np.zeros(m_b.shape, dtype=np.float32), np.zeros(len(g_b), dtype=np.float32))
        sp_batch = sp_pool.drain_samples()
        unforced = sp_batch["legal_mask"].sum(axis=1) > 1
        assert sp_batch["policy_weight"].size > 0
        assert np.all(sp_batch["policy_weight"][unforced] == 1.0)
    finally:
        sp_pool.close()

    # Verify FP16 exported bundle loads cleanly and matches FP32 within < 1e-3!
    export_dir = out_dir / "export"
    assert (export_dir / "pokezero_2p_v1.fp16.bin").exists()
    assert (export_dir / "manifest.json").exists()
    assert (export_dir / "golden_eval_vectors.json").exists()
    assert summary["export_manifest"]["max_fp16_logit_err"] < 1e-3
    assert summary["export_manifest"]["max_fp16_value_err"] < 1e-3
    reloaded = load_fp16_bundle(export_dir)
    assert reloaded.count_parameters() == summary["export_manifest"]["param_count"]

    # Verify resume from latest.pt advances iteration 2 cleanly!
    cfg2 = TrainConfig(**{**cfg.__dict__, "total_iterations": 2})
    summary2 = run_training(cfg2, resume_path=str(out_dir / "checkpoints" / "latest.pt"))
    assert summary2["iter"] == 2
    assert summary2["global_step"] == 8


def test_paired_stats_and_batched_arena_model_vs_model() -> None:
    # Verify paired bootstrap CI and Bradley-Terry Elo fit
    scores = np.array([1.0, 0.5, 1.0, 1.0, 0.0, 1.0, 1.0, 1.0, 0.5, 0.5], dtype=np.float32)
    st = summarize_paired_scores(scores)
    assert st["num_pairs"] == 5.0
    assert abs(st["win_rate"] - 0.75) < 1e-6
    assert st["ci95_low"] <= st["win_rate"] <= st["ci95_high"]

    elos = fit_bradley_terry_elo(
        ["Legacy", "Master", "PokeZero"],
        [("Master", "Legacy", 85.0, 100), ("PokeZero", "Master", 90.0, 100)],
        anchor_name="Legacy",
    )
    assert elos["PokeZero"] > elos["Master"] > elos["Legacy"]

    # Identical model vs itself in seat-swapped pairs must score EXACTLY 50.0% (zero role bias)!
    m1 = PokeZeroNet().eval()
    eval_m1 = make_torch_eval_fn(m1, torch.device("cpu"), False)
    res = run_batched_arena(
        eval_challenger=eval_m1,
        eval_opponent=eval_m1,
        num_pairs=3,
        seed_base=9000,
        opponent_mode=0,
        ch_worlds=2,
        ch_m=4,
        ch_sims=8,
        op_worlds=2,
        op_m=4,
        op_sims=8,
    )
    assert res["scores"].shape == (6,)
    assert all(float(s) in (0.0, 0.5, 1.0) for s in res["scores"])
    assert abs(float(res["scores"].mean()) - 0.5) < 1e-6, f"Role bias detected: {res['scores']}"
    assert all(int(t) > 0 for t in res["turns"])

    # Malformed canonical actions must raise ValueError cleanly instead of crashing C++!
    g_bad = SingleGame(seed=1)
    for bad_spec in ["TAKE_THREE:red,blue,black,pink,yellow,red,blue", "BUY:B", "DISCARD:1,2", "EVOLVE:nope"]:
        try:
            g_bad.apply_canonical_action(bad_spec)
            assert False, f"Expected ValueError for malformed spec {bad_spec}"
        except ValueError:
            pass
    g_bad.close()
