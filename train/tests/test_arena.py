"""Cross-language C++/PyTorch <-> real Dart Arena bridge verification (2P, 3P, AND 4P)."""

from __future__ import annotations

import sys
from pathlib import Path

import torch

TRAIN_ROOT = Path(__file__).resolve().parents[1]
if str(TRAIN_ROOT) not in sys.path:
    sys.path.insert(0, str(TRAIN_ROOT))

from pokezero.arena import (  # noqa: E402
    DartOpponentBridge,
    benchmark_single_thread_cpu_latency,
    eval_elo_ladder,
    eval_vs_dart,
)
from pokezero.model import PokeZeroNet, export_fp16_bundle  # noqa: E402
from pokezero.trainer import collect_golden_obs  # noqa: E402


def test_cross_language_dart_arena_2p_3p_4p(tmp_path: Path) -> None:
    torch.set_num_threads(2)
    torch.manual_seed(42)
    model = PokeZeroNet().eval()
    bundle_dir = tmp_path / "bundle"
    export_fp16_bundle(model, bundle_dir, golden_obs=collect_golden_obs(4))

    # 0. Verify illegal PASS is rejected by Dart bridge when legal moves exist (4P)
    bridge = DartOpponentBridge()
    try:
        bridge.new_game(12000, num_players=4)
        try:
            bridge.apply("PASS")
            assert False, "Expected Dart bridge to reject PASS while legal moves exist"
        except RuntimeError:
            pass
    finally:
        bridge.close()

    # 1. Cross-language full N-seat rotation vs REAL Dart Legacy1Ply in 2P, 3P, AND 4P!
    #    Every single move asserts bit-for-bit C++ == Dart state fingerprint agreement!
    for np_cnt in (2, 3, 4):
        res_leg = eval_vs_dart(
            model_path=bundle_dir,
            dart_agent="legacy",
            num_players=np_cnt,
            num_seeds=1,
            seed_base=11000 + np_cnt * 100,
            num_worlds=2,
            max_considered=4,
            total_sims=8,
            device_str="cpu",
            workers=2,
        )
        assert res_leg["num_players"] == np_cnt
        assert res_leg["num_games"] == float(np_cnt)
        assert res_leg["avg_turns"] > 10.0

    # 2. Cross-language 4P match (1 seed x 4 seats = 4 games) vs REAL Dart Master (ISMC-320)!
    res_master_4p = eval_vs_dart(
        model_path=bundle_dir,
        dart_agent="master",
        num_players=4,
        num_seeds=1,
        seed_base=12400,
        num_worlds=2,
        max_considered=4,
        total_sims=8,
        device_str="cpu",
        workers=2,
    )
    assert res_master_4p["num_games"] == 4.0
    assert res_master_4p["stalemates"] == 0

    # 3. Single-thread end-to-end 4P CPU latency harness smoke check
    lat = benchmark_single_thread_cpu_latency(
        bundle_dir, num_players=4, num_positions=4, configs=[(2, 4, 8)]
    )
    assert lat["N4_D2_m4_s8"]["p50_ms"] > 0.0

    # 4. Duplicate checkpoint basenames get distinct Elo entries (2P)
    b2 = tmp_path / "bundle2"
    export_fp16_bundle(model, b2, golden_obs=collect_golden_obs(2))
    ladder = eval_elo_ladder(
        [bundle_dir / "pokezero_uni_v1.pt", b2 / "pokezero_uni_v1.pt"],
        num_players=2,
        device_str="cpu",
        use_bf16=False,
        num_seeds=1,
        worlds=2,
        max_considered=4,
        sims=0,
    )
    assert len(ladder["elos"]) == 4  # Legacy1Ply, ISMC-320, plus 2 distinct checkpoint entries
