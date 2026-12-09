# PokeZero-Uni — Gumbel-AlphaZero MaxN Training Stack (`train/`)

Unified 2P / 3P / 4P reinforcement-learning engine and training pipeline for **Splendor: Pokémon**, producing the `4.14 MB` `PZ02` FP16 neural network weights deployed in the Android app (`v2.8.0`, calibrated to `~1990 Elo` pure neural policy / `~2340 Elo` full search).

---

## Architecture Highlights

- **C++17 / OpenMP Engine & MCTS (`train/cpp/`)**:
  - `engine.hpp` + `cards_data.hpp`: Bit-exact C++17 port of the root TypeScript Golden Oracle, verified across 5,479 deterministic multi-seed steps.
  - `action_map.hpp` & `features.hpp`: 80-action canonical space, 176-dim global features + 26×58 card-slot features with strict `redact_rl_for_player()` fair information-set isolation (hidden `drawPile` and opponent blind reserves are never exposed).
  - `mcts_lib.cpp`: Vectorized Multi-World MaxN Gumbel Sequential-Halving self-play pool + Eval-time Root-Pooled PUCT with `N/2` sigma scaling, `2/N` PUCT scaling, and intra-game exact DAG transposition table.
- **Permutation-Equivariant Transformer (`train/pokezero/model.py`)**:
  - Exact $4!^3 \times 3!^4$ slot-group permutation equivariance across board tiers and player reservations, active-seat probability masking for unified 2P/3P/4P value heads (win-share distribution + score-diff + remaining-turns auxiliary heads).
  - Default `v3` production config: `d_model=192`, `n_heads=6`, `n_layers=6`, `d_ff=384` (`2,170,804` parameters → `4,341,644` bytes `PZ02-fp16`).
- **Training Pipeline (`train/pokezero/trainer.py`)**:
  - KataGo Playout Cap Randomization (only full-search positions enter the replay buffer).
  - Optional `torch.compile(mode="reduce-overhead")` CUDA Graphs with static batch-bucket padding (`+46%` self-play throughput on RTX 3090).
  - Atomic checkpoint saving/resuming, multi-stage distillation via `--reset-schedule` (persisting `stage_start_iter`), and automated `PZ02` FP16 export + golden evaluation vector dump.

---

## Quick Start

### 1. Golden Oracle Verification (Zero Python Dependencies)

Requires only `g++` (C++17) and Python 3:

```bash
python3 train/scripts/run_golden_verify.py
```

This checks that `train/cpp/cards_data.hpp` matches `src/data/cards.ts`, compiles `verify_golden.cpp` with `-Wall -Wextra -Werror`, and replays all 5,479 golden steps across 2P/3P/4P seeds.

### 2. Install Python Dependencies & Run Tests

```bash
pip install -r train/requirements.txt
pytest train/tests/
```

All tests in `train/tests/` run strictly on CPU and verify:
- Exact slot-group permutation equivariance & 2P/3P/4P active-seat masking
- Strict blind-reserve & hidden-deck invariance across 2P/3P/4P MCTS
- MaxN seat-rotation correctness & 4P exact 25.0% self-play symmetry
- KataGo playout-cap replay filtering, checkpoint resume, `--reset-schedule`, and `PZ02` FP16 round-trip fidelity (`< 1e-3` error)

---

## Training Recipes

### Stage 1: Unified 2P/3P/4P Base Training (`iters 1..175`)

```bash
PYTHONPATH=train python3 -m pokezero.trainer \
  --out-dir runs/pokezero_uni_v3_base \
  --export-stem pokezero_uni_v3 \
  --d-model 192 --n-heads 6 --n-layers 6 --d-ff 384 \
  --num-games 2048 --compile \
  --fast-worlds 1 --fast-m 4 --fast-sims 24 \
  --full-worlds 2 --full-m 8 --full-sims 128 --full-prob 0.25 \
  --games-per-iter 2000 --iters 175 --eval-every 10
```

### Stage 2: Deep-Search Distillation Continuation (`iters 176..275`)

```bash
PYTHONPATH=train python3 -m pokezero.trainer \
  --resume runs/pokezero_uni_v3_base/checkpoints/latest.pt \
  --reset-schedule \
  --out-dir runs/pokezero_uni_v3_distill \
  --export-stem pokezero_uni_v3 \
  --num-games 2048 --compile \
  --fast-worlds 2 --fast-m 8 --fast-sims 48 \
  --full-worlds 2 --full-m 16 --full-sims 512 --full-prob 0.35 \
  --games-per-iter 2000 --iters 275 --eval-every 10
```

### Exporting Weights for the Android App

Training automatically exports `<out-dir>/export/<export-stem>.fp16.bin` and `manifest.json` (plus `golden_eval_vectors.json` for INT8 numerical parity checks). Copy the exported `.fp16.bin` to `app/assets/models/pokezero_uni_v3.fp16.bin` before building the APK.

### Arena Benchmarking (`train/pokezero/arena.py`)

Run seat-rotated paired benchmarks across 2P/3P/4P against Dart `master` (`ISMC-320`) or compare checkpoints on a Bradley-Terry Elo ladder. On a fresh checkout, generate Flutter's Dart package config in `app/` first:

```bash
(cd app && flutter pub get)
PYTHONPATH=train python3 -m pokezero.arena \
  --mode dart --model runs/pokezero_uni_v3_distill/export \
  --num-players 4 --dart-agent master --seeds 24 --worlds 4 --sims 256
```
