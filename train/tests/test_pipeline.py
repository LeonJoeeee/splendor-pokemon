"""Unified 2P/3P/4P MaxN pipeline tests (strictly CPU-only — zero leonserver GPU usage).

Verifies:
1. PokeZeroNet (PZ02) exact 4!^3 * 3!^4 slot-group permutation equivariance, active-seat
   probability masking (2P/3P/4P), and cross-opponent reserve owner distinction.
2. Multi-World MaxN MCTS strict blind-reserve & hidden-deck invariance across 2P, 3P, 4P.
3. 4P fair ISMC warmstart teacher all-seat rollout validity (no 2P seat-index UB).
4. Mixed 2P/3P/4P CPU smoke training, KataGo full-search-only replay, checkpoint resume,
   and PZ02 FP16 binary export roundtrip (< 1e-3 error).
5. Seat-rotated stats, Bradley-Terry Elo, 4P identical-model exact 25.0% symmetry, and
   malformed canonical action error handling.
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
    SelfPlayPool,
    SingleGame,
    generate_ismc_warmstart,
    run_batched_arena,
    search_single_position,
)
from pokezero.model import PokeZeroNet, load_fp16_bundle  # noqa: E402
from pokezero.stats import (  # noqa: E402
    fit_bradley_terry_elo,
    summarize_paired_scores,
    summarize_seat_rotated_scores,
)
from pokezero.trainer import (  # noqa: E402
    TrainConfig,
    make_torch_eval_fn,
    run_training,
)


def test_model_slot_permutation_equivariance_and_seat_masking() -> None:
    torch.manual_seed(7)
    model = PokeZeroNet().eval()
    assert 700_000 < model.count_parameters() < 1_100_000

    for num_players in (2, 3, 4):
        game = SingleGame(seed=1234 + num_players * 17, num_players=num_players)
        rng = np.random.default_rng(1234 + num_players)
        for _ in range(12 + num_players * 4):
            if game.is_over:
                break
            mask = game.legal_mask()
            legal = np.where(mask > 0)[0]
            game.apply_rl_action(int(rng.choice(legal)))
        g, c = game.encode_obs(game.current_player)
        mask = game.legal_mask()
        game.close()

        # Permute ALL 7 slot groups: tier1[0..3], tier2[4..7], tier3[8..11],
        # my_res[14..16], opp1_res[17..19], opp2_res[20..22], opp3_res[23..25].
        p_t1 = [2, 0, 3, 1]
        p_t2 = [3, 1, 0, 2]
        p_t3 = [1, 3, 2, 0]
        p_mr = [2, 0, 1]
        p_o1 = [1, 2, 0]
        p_o2 = [2, 1, 0]
        p_o3 = [0, 2, 1]

        card_perm = (
            p_t1
            + [4 + i for i in p_t2]
            + [8 + i for i in p_t3]
            + [12, 13]
            + [14 + i for i in p_mr]
            + [17 + i for i in p_o1]
            + [20 + i for i in p_o2]
            + [23 + i for i in p_o3]
        )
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

        wp1 = out1["win_probs"][0].numpy()
        wp2 = out2["win_probs"][0].numpy()
        assert abs(float(wp1.sum()) - 1.0) < 1e-5
        for inactive_seat in range(num_players, 4):
            assert wp1[inactive_seat] == 0.0, f"Inactive seat {inactive_seat} non-zero in {num_players}P"
        assert float(np.max(np.abs(wp1 - wp2))) < 1e-5
        assert float(np.max(np.abs(out1["score_diff"][0].numpy() - out2["score_diff"][0].numpy()))) < 1e-5
        assert abs(float(out1["rem_turns"].item() - out2["rem_turns"].item())) < 1e-5

        l1_perm = out1["policy_logits"][0].numpy()[act_perm]
        l2 = out2["policy_logits"][0].numpy()
        valid = m_perm > 0
        max_diff = float(np.max(np.abs(l1_perm[valid] - l2[valid])))
        assert max_diff < 1e-4, f"{num_players}P equivariance violation: max_diff={max_diff}"

    # Verify cross-opponent reserve ownership IS distinguishable (opp1 vs opp2 owner_rel)!
    g4 = SingleGame(seed=9999, num_players=4)
    g4.apply_rl_action(17)  # P0 reserves board[0] visibly
    g4.apply_rl_action(35)  # P1 takes 3 tokens
    g4.apply_rl_action(35)  # P2 takes 3 tokens -> now P3's turn, P0 is rel_seat=1 (slots 17..19)
    obs_g, obs_c = g4.encode_obs(g4.current_player)
    mask4 = g4.legal_mask()
    g4.close()
    assert obs_c[17, 0] == 1.0 and obs_c[17, 13] == 1.0  # present + owner_rel=1
    obs_c_moved = obs_c.copy()
    obs_c_moved[20] = obs_c_moved[17].copy()
    obs_c_moved[20, 13] = 0.0
    obs_c_moved[20, 14] = 1.0  # move card ownership from rel_seat=1 to rel_seat=2
    obs_c_moved[17] = 0.0
    with torch.inference_mode():
        o_a = model(torch.from_numpy(obs_g[None]), torch.from_numpy(obs_c[None]), torch.from_numpy(mask4[None]))
        o_b = model(torch.from_numpy(obs_g[None]), torch.from_numpy(obs_c_moved[None]), torch.from_numpy(mask4[None]))
    assert float(np.max(np.abs(o_a["win_probs"].numpy() - o_b["win_probs"].numpy()))) > 1e-5


def test_mcts_strict_blind_reserve_invariance_2p_3p_4p() -> None:
    torch.manual_seed(99)
    model = PokeZeroNet().eval()
    eval_fn = make_torch_eval_fn(model, torch.device("cpu"), use_bf16=False)

    for num_players in (2, 3, 4):
        g1 = SingleGame(seed=5555 + num_players * 100, num_players=num_players)
        g1.apply_rl_action(30)  # P0 blind reserves tier2 deck top -> now P1's turn!
        assert g1.current_player == 1

        g2 = g1.clone()
        assert g2.mutate_hidden_for_test(opp_idx=0) is True
        assert g1.fingerprint() != g2.fingerprint()

        act1, pi1 = search_single_position(
            g1, eval_fn, num_worlds=4, max_considered=8, total_sims=48, add_gumbel=False
        )
        act2, pi2 = search_single_position(
            g2, eval_fn, num_worlds=4, max_considered=8, total_sims=48, add_gumbel=False
        )
        assert act1 == act2, f"Blind-reserve action leak in {num_players}P"
        assert float(np.max(np.abs(pi1 - pi2))) < 1e-6, f"Blind-reserve pi leak in {num_players}P"
        assert abs(float(pi1.sum()) - 1.0) < 1e-5
        g1.close()
        g2.close()


def test_ismc_warmstart_4p_all_seats() -> None:
    ws = generate_ismc_warmstart(num_games=4, seed_base=4242, player_mix_mode=4, rollouts=16)
    assert ws["win_target"].shape[0] > 40
    assert ws["win_target"].shape[1] == 4
    assert ws["score_diff"].shape[1] == 4
    assert np.all(np.isfinite(ws["obs_global"]))
    assert np.all(np.isfinite(ws["obs_cards"]))
    assert np.allclose(ws["win_target"].sum(axis=1), 1.0, atol=1e-5)
    # In 4P all 4 seat-active flags must be 1.0
    assert np.all(ws["obs_global"][:, [79, 103, 127, 151]] == 1.0)


def test_smoke_training_resume_and_fp16_export(tmp_path: Path) -> None:
    torch.set_num_threads(4)
    out_dir = tmp_path / "smoke_uni"
    cfg = TrainConfig(
        out_dir=str(out_dir),
        device="cpu",
        use_bf16=False,
        use_compile=False,
        seed=101,
        dropout=0.10,
        player_mix_mode=0,  # mixed 2P/3P/4P
        warmstart_games=4,
        warmstart_rollouts=16,
        warmstart_epochs=1,
        num_concurrent_games=8,
        fast_worlds=1,
        fast_m=2,
        fast_sims=4,
        full_worlds=2,
        full_m=4,
        full_sims=12,
        full_prob=0.50,
        total_iterations=1,
        games_per_iter=4,
        replay_capacity=20000,
        min_replay_samples=32,
        batch_size=32,
        train_steps_per_iter=4,
        eval_every=1,
        eval_seeds=1,
        eval_ch_worlds=2,
        eval_ch_m=2,
        eval_ch_sims=4,
        save_every=1,
    )
    summary = run_training(cfg)
    assert summary["total_games"] >= 4
    assert np.isfinite(summary["loss"])
    assert np.isfinite(summary["pol_loss"])
    assert np.isfinite(summary["win_loss"])
    assert summary["fresh_win_ce"] is not None and np.isfinite(summary["fresh_win_ce"])
    assert summary["fresh_pol_ce"] is not None and np.isfinite(summary["fresh_pol_ce"])
    assert (out_dir / "checkpoints" / "gen_000_warmstart.pt").exists()
    assert "arena_4p_vs_legacy" in summary
    assert "arena_4p_vs_ismc320" in summary
    assert "arena_3p_vs_ismc320" in summary
    assert "arena_2p_vs_ismc320" in summary

    # Verify KataGo Playout Cap Randomization: only full-search steps enter replay
    sp_pool = SelfPlayPool(
        num_games=4,
        base_seed=31415,
        player_mix_mode=0,
        fast_worlds=1,
        fast_m=2,
        fast_sims=2,
        full_worlds=1,
        full_m=2,
        full_sims=4,
        full_prob=0.25,
    )
    try:
        while sp_pool.stats()[0] < 4:
            g_b, c_b, m_b = sp_pool.step_collect()
            uniform_win = np.full((len(g_b), 4), 0.25, dtype=np.float32)
            sp_pool.step_apply(np.zeros(m_b.shape, dtype=np.float32), uniform_win)
        sp_batch = sp_pool.drain_samples()
        unforced = sp_batch["legal_mask"].sum(axis=1) > 1
        assert sp_batch["policy_weight"].size > 0
        assert np.all(sp_batch["policy_weight"][unforced] == 1.0)
        assert np.allclose(sp_batch["win_target"].sum(axis=1), 1.0, atol=1e-5)
    finally:
        sp_pool.close()

    # Verify PZ02 FP16 exported bundle loads cleanly and matches FP32 within < 1e-3!
    export_dir = out_dir / "export"
    assert (export_dir / "pokezero_uni_v1.fp16.bin").exists()
    assert (export_dir / "manifest.json").exists()
    assert (export_dir / "golden_eval_vectors.json").exists()
    assert summary["export_manifest"]["format"] == "PZ02-fp16"
    assert summary["export_manifest"]["max_fp16_logit_err"] < 1e-3
    assert summary["export_manifest"]["max_fp16_value_err"] < 1e-3
    reloaded = load_fp16_bundle(export_dir)
    assert reloaded.count_parameters() == summary["export_manifest"]["param_count"]

    # Verify resume from latest.pt advances iteration 2 cleanly!
    cfg2 = TrainConfig(**{**cfg.__dict__, "total_iterations": 2})
    summary2 = run_training(cfg2, resume_path=str(out_dir / "checkpoints" / "latest.pt"))
    assert summary2["iter"] == 2
    assert summary2["global_step"] == 8

    # Verify --reset-schedule resets global_step for a new distillation stage while keeping iter & total_games continuous!
    cfg3 = TrainConfig(
        **{**cfg.__dict__, "total_iterations": 4, "reset_schedule": True, "eval_every": 0, "warmup_steps": 1}
    )
    # Run iter 3 only first, then resume iter 4 WITHOUT --reset-schedule and verify stage_start_iter=3 persists!
    cfg3a = TrainConfig(**{**cfg3.__dict__, "total_iterations": 3})
    summary3 = run_training(cfg3a, resume_path=str(out_dir / "checkpoints" / "latest.pt"))
    assert summary3["iter"] == 3
    assert summary3["global_step"] == cfg3a.train_steps_per_iter
    assert summary3["total_games"] > summary2["total_games"]

    cfg4 = TrainConfig(
        **{**cfg.__dict__, "total_iterations": 4, "reset_schedule": False, "eval_every": 0, "warmup_steps": 1}
    )
    summary4 = run_training(cfg4, resume_path=str(out_dir / "checkpoints" / "latest.pt"))
    assert summary4["iter"] == 4
    assert summary4["global_step"] == 2 * cfg4.train_steps_per_iter
    # Stage spans iters 3..4 (8 steps total), so at step 8 cosine decay must reach lr_min exactly!
    assert abs(summary4["lr"] - cfg4.lr_min) < 1e-6


def test_seat_rotated_stats_and_4p_exact_symmetry() -> None:
    scores_2p = np.array([1.0, 0.5, 1.0, 1.0, 0.0, 1.0, 1.0, 1.0, 0.5, 0.5], dtype=np.float32)
    st2 = summarize_paired_scores(scores_2p)
    assert st2["num_pairs"] == 5.0
    assert abs(st2["win_rate"] - 0.75) < 1e-6
    assert st2["ci95_low"] <= st2["win_rate"] <= st2["ci95_high"]

    scores_4p = np.array([1.0, 0.0, 0.0, 0.0, 0.5, 0.5, 0.0, 0.0], dtype=np.float32)
    st4 = summarize_seat_rotated_scores(scores_4p, num_players=4)
    assert st4["num_players"] == 4
    assert st4["num_seeds"] == 2.0
    assert abs(st4["win_rate"] - 0.25) < 1e-6
    assert len(st4["as_seat_win_rates"]) == 4

    elos = fit_bradley_terry_elo(
        ["Legacy", "Master", "PokeZero"],
        [("Master", "Legacy", 85.0, 100), ("PokeZero", "Master", 90.0, 100)],
        anchor_name="Legacy",
    )
    assert elos["PokeZero"] > elos["Master"] > elos["Legacy"]

    # Identical model vs itself in 4P full 4-seat rotation MUST score EXACTLY 25.0% (zero seat bias)!
    m1 = PokeZeroNet().eval()
    eval_m1 = make_torch_eval_fn(m1, torch.device("cpu"), False)
    res4 = run_batched_arena(
        eval_challenger=eval_m1,
        eval_opponent=eval_m1,
        num_seeds=2,
        num_players=4,
        seed_base=9000,
        opponent_mode=0,
        ch_worlds=2,
        ch_m=4,
        ch_sims=8,
        op_worlds=2,
        op_m=4,
        op_sims=8,
    )
    assert res4["scores"].shape == (8,)
    assert abs(float(res4["scores"].mean()) - 0.25) < 1e-6, f"4P seat bias detected: {res4['scores']}"
    assert all(int(t) > 0 for t in res4["turns"])

    # Direct MaxN 4P seat-rotation verification:
    # At P0's opening turn, child states have current_player == P1, where P0 is rel_seat=3
    # (global offset 79 + 3*24 = 151; P0's red balls tokens[0] are at 151 + 10 = 161!).
    # Make a controlled eval_fn give P0 (rel[3]) high win prob ONLY when P0 took a red ball,
    # while giving P1 (rel[0]) high win prob when P0 did NOT take a red ball.
    # Correct MaxN rotation MUST pick a move giving P0 red, whereas reading rel[0] or 1-rel[0] fails!
    g_maxn = SingleGame(seed=4242, num_players=4)
    assert g_maxn.current_player == 0

    def maxn_probe_eval(obs_g: np.ndarray, obs_c: np.ndarray, mask: np.ndarray):
        b = obs_g.shape[0]
        logits = np.zeros((b, 80), dtype=np.float32)
        logits[mask == 0] = -1e9
        win_p = np.full((b, 4), 0.25, dtype=np.float32)
        for i in range(b):
            # In P1's child view, rel_seat=3 is P0 (block starts at 151, tokens[0..5] at 161..166)
            p0_has_red_in_p1_view = obs_g[i, 161] > 0.05
            if p0_has_red_in_p1_view:
                # Great for P0 (rel[3]), bad for P1 (rel[0])
                win_p[i] = [0.03, 0.03, 0.03, 0.91]
            else:
                # Great for P1 (rel[0]), bad for P0 (rel[3])
                win_p[i] = [0.91, 0.03, 0.03, 0.03]
        return logits, win_p

    chosen_maxn, _ = search_single_position(
        g_maxn, maxn_probe_eval, num_worlds=2, max_considered=8, total_sims=80, add_gumbel=False
    )
    g_maxn.apply_rl_action(chosen_maxn)
    assert g_maxn.current_player == 1
    g_after, _ = g_maxn.encode_obs(1)
    assert g_after[161] > 0.05, (
        f"MaxN seat rotation bug: P0 chose action {chosen_maxn} without red ball "
        f"(obs_g[161]={g_after[161]})"
    )
    g_maxn.close()

    # Verify low-concurrency SelfPlayPool (num_games=1) with player_mix_mode=0 cycles across 2P, 3P, AND 4P!
    seen_counts = set()
    p1 = SelfPlayPool(
        num_games=1,
        base_seed=7777,
        player_mix_mode=0,
        fast_worlds=1,
        fast_m=2,
        fast_sims=2,
        full_worlds=1,
        full_m=2,
        full_sims=2,
        full_prob=1.0,
    )
    try:
        while p1.stats()[0] < 8:
            g_b, c_b, m_b = p1.step_collect()
            if g_b.shape[0] == 0:
                break
            n_active = int(round(float(g_b[0, [79, 103, 127, 151]].sum())))
            seen_counts.add(n_active)
            p1.step_apply(np.zeros(m_b.shape, dtype=np.float32), np.full((len(g_b), 4), 0.25, dtype=np.float32))
    finally:
        p1.close()
    assert seen_counts == {2, 3, 4}, f"Low-concurrency pool missed player counts: {seen_counts}"

    # Malformed canonical actions must raise ValueError cleanly instead of crashing C++!
    g_bad = SingleGame(seed=1, num_players=4)
    for bad_spec in ["TAKE_THREE:red,blue,black,pink,yellow,red,blue", "BUY:B", "DISCARD:1,2", "EVOLVE:nope"]:
        try:
            g_bad.apply_canonical_action(bad_spec)
            assert False, f"Expected ValueError for malformed spec {bad_spec}"
        except ValueError:
            pass
    g_bad.close()


def test_player_count_sigma_and_puct_scaling():
    """Verifies closed-form N/2 Gumbel sigma scaling and 2/N PUCT exploration scaling."""
    # Action 52 = TakeThree single red; Action 53 = TakeThree single blue (both legal on turn 1).
    # Setting both root logits to +50 guarantees they are the sole 2 sequential-halving candidates
    # regardless of Gumbel noise, each getting exactly 1 visit when num_worlds=1, total_sims=2.
    act_red, act_blue = 52, 53
    observed_log_ratios = {}

    for num_players in (2, 3, 4):
        game = SingleGame(seed=9191, num_players=num_players)
        # In P1's child view, P0 sits at rel_seat = num_players - 1:
        # red token feature index = 79 + (num_players - 1) * 24 + 10.
        p0_red_idx = 79 + (num_players - 1) * 24 + 10

        def sigma_eval(obs_g: np.ndarray, obs_c: np.ndarray, mask: np.ndarray):
            b = obs_g.shape[0]
            logits = np.full((b, 80), -20.0, dtype=np.float32)
            logits[:, act_red] = 50.0
            logits[:, act_blue] = 50.0
            logits[mask == 0] = -1e9
            win_p = np.zeros((b, 4), dtype=np.float32)
            for i in range(b):
                # Root (P0 turn 1) has equal tokens; child (P1) reveals whether P0 took red vs blue.
                is_p0_red = obs_g[i, p0_red_idx] > 0.05
                q_p0 = 0.60 if is_p0_red else 0.20
                rem = (1.0 - q_p0) / float(num_players - 1)
                for r in range(num_players):
                    win_p[i, r] = q_p0 if r == (num_players - 1) else rem
            return logits, win_p

        _, pi_imp = search_single_position(
            game, sigma_eval, num_worlds=1, max_considered=2, total_sims=2, add_gumbel=True
        )
        log_ratio = float(np.log(pi_imp[act_red] / pi_imp[act_blue]))
        expected = (50.0 + 1.0) * 0.1 * (num_players * 0.5) * (0.60 - 0.20)
        assert abs(log_ratio - expected) < 1e-3, (
            f"{num_players}P sigma scaling mismatch: got {log_ratio:.5f}, expected {expected:.5f}"
        )
        observed_log_ratios[num_players] = log_ratio
        game.close()

    assert abs(observed_log_ratios[4] / observed_log_ratios[2] - 2.0) < 1e-3
    assert abs(observed_log_ratios[3] / observed_log_ratios[2] - 1.5) < 1e-3

    # Verify eval-mode PUCT (2/N scaling): with identical prior gap favoring blue (logit diff 0.6)
    # and identical Q gap favoring red (+0.08), 4P (half c_puct) MUST allocate strictly more visit
    # share to higher-Q red than 2P does.
    red_share = {}
    for num_players in (2, 4):
        game = SingleGame(seed=9191, num_players=num_players)
        p0_red_idx = 79 + (num_players - 1) * 24 + 10

        def puct_eval(obs_g: np.ndarray, obs_c: np.ndarray, mask: np.ndarray):
            b = obs_g.shape[0]
            logits = np.full((b, 80), -30.0, dtype=np.float32)
            logits[:, act_red] = 0.0
            logits[:, act_blue] = 0.6  # higher prior on worse-Q blue
            logits[mask == 0] = -1e9
            win_p = np.zeros((b, 4), dtype=np.float32)
            for i in range(b):
                is_p0_red = obs_g[i, p0_red_idx] > 0.05
                q_p0 = 0.34 if is_p0_red else 0.26  # exact +0.08 Q advantage for red
                rem = (1.0 - q_p0) / float(num_players - 1)
                for r in range(num_players):
                    win_p[i, r] = q_p0 if r == (num_players - 1) else rem
            return logits, win_p

        _, pi_eval = search_single_position(
            game, puct_eval, num_worlds=1, max_considered=4, total_sims=40, add_gumbel=False
        )
        red_share[num_players] = float(pi_eval[act_red])
        game.close()

    assert red_share[4] > red_share[2] + 0.05, (
        f"Expected 4P (2/N scaled c_puct) to exploit +0.08 Q advantage more sharply than 2P: "
        f"4P={red_share[4]:.3f}, 2P={red_share[2]:.3f}"
    )


def test_padded_eval_fn_matches_unpadded() -> None:
    """Static bucket padding for CUDA-graphed inference must match unpadded outputs exactly."""
    torch.manual_seed(17)
    model = PokeZeroNet().eval()
    eval_ref = make_torch_eval_fn(model, torch.device("cpu"), use_bf16=False)
    eval_pad = make_torch_eval_fn(model, torch.device("cpu"), use_bf16=False, pad_buckets=(8, 16))

    # Build 20 realistic positions across 2P/3P/4P
    gs, cs, ms = [], [], []
    for idx in range(20):
        g = SingleGame(seed=2026 + idx * 19, num_players=(2, 3, 4)[idx % 3])
        obs_g, obs_c = g.encode_obs(g.current_player)
        gs.append(obs_g)
        cs.append(obs_c)
        ms.append(g.legal_mask())
        g.close()
    obs_g_all = np.stack(gs)
    obs_c_all = np.stack(cs)
    mask_all = np.stack(ms)

    for b in (0, 1, 5, 8, 13, 20):
        g_b = obs_g_all[:b]
        c_b = obs_c_all[:b]
        m_b = mask_all[:b]
        l_ref, w_ref = eval_ref(g_b, c_b, m_b)
        l_pad, w_pad = eval_pad(g_b, c_b, m_b)
        assert l_pad.shape == (b, 80) and w_pad.shape == (b, 4)
        if b > 0:
            valid = m_b > 0
            assert float(np.max(np.abs(l_ref[valid] - l_pad[valid]))) < 1e-5
            assert float(np.max(np.abs(w_ref - w_pad))) < 1e-5
