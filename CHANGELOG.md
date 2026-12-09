# Changelog

All notable changes to **Splendor: Pokémon** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [2.8.0] - 2026-12-08

### Added
- **PokeZero-Uni v3-DeepDistill (`gen_265`, 4.14 MB PZ02 FP16)**: Trained to 450,011 cumulative 2P/3P/4P self-play games with deep-search distillation (`full = 2×512 = 1,024` sims, `full_m = 16`, `full_prob = 0.35`). Beats `v2` across all player counts at equal compute (`2P: 68.8% / +137 Elo`, `3P: 48.6%`, `4P: 33.3%`).
- **Elo-Calibrated 5-Tier Pokémon Trainer AI Ladder** (unified Bradley-Terry Elo scale, zero APK bloat from a single 4.14 MB weight file):
  - `新手` (`casual`, `~1000 Elo`) — rule-based greedy starter
  - `训练家` (`trainer`, `~1440 Elo`) — lightweight fair ISMC-72
  - `馆主` (`master`, `~1630 Elo`) — deep fair ISMC-320 + CRN variance reduction
  - `四天王` (`eliteFour`, `~1990 Elo`) — **new tier**, PokeZero `v3` pure neural policy (`1×0`, ~2 ms instant response)
  - `冠军` (`champion`, `~2340 Elo`) — PokeZero `v3` full 4-thread parallel search (`4×1,024 = 4,096` sims)
- **Training Stack Upgrades**: Exact intra-game DAG transposition table & depth-cap expanded-node protection in `train/cpp/mcts_lib.cpp`; `torch.compile(mode="reduce-overhead")` CUDA Graphs with static bucket padding (`+46%` throughput: `102k → ~149k eval/s`), `--fast-m/--full-m`, and persistent `stage_start_iter` for `--reset-schedule` in `train/pokezero/trainer.py`.
- **Thorough Open-Source Release Infrastructure**: Bilingual `README.md` / `README_EN.md`, `app/README.md`, `train/README.md`, `app/tool/fetch_model.dart` (SHA-256 verified weight downloader), `train/requirements.txt`, `DISCLAIMER.md`, `THIRD_PARTY_NOTICES.md`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, GitHub Issue/PR templates, and `train-cpp` Golden Oracle CI verification.

### Changed
- Honest Elo display when the native PokeZero model is unavailable (`Elo ~1630` fallback to `馆主` ISMC).
- Removed hardcoded personal filesystem paths in `scripts/fetch-sprites.mjs`, `scripts/gen-cards.mjs`, and `train/pokezero/trainer.py`.
- Removed 14 MB of unreferenced legacy Web UI verification screenshots (`tests/evidence/`).
- Separated `DISCLAIMER.md` from `LICENSE` so GitHub cleanly detects standard MIT licensing.

## [2.7.1] - 2026-12-07

### Added
- **PokeZero Mobile Engine Turbo (`app/android/app/src/main/cpp/pokezero_mobile.cpp`)**:
  - Online per-channel INT8 quantization of the 6-layer Transformer with ARM64 `FEAT_DotProd` (`vdotq_s32`) and AVX2 zero-overflow tiled kernels (`32/32` Top-1 match vs. FP32 PyTorch, `0.140%` mean win-probability error).
  - Padé GELU approximation, exact intra-game DAG transposition table, 64-shard 8,192-slot public-state NN evaluation cache, persistent 4-thread Mode A parallel multi-world search, and mathematical early stopping.
  - Overlapping background AI pre-thinking during turn-transition animations in `SoloController` and `RoomHost`.
  - Upgraded `冠军` search budget to `4×1,024 = 4,096` simulations.

## [2.7.0] - 2026-12-06

### Added
- **32-Bit Neo-Retro HD Pixel Tabletop Art System**:
  - Bundled SIL OFL 1.1 `FusionPixel12-zh` pixel font, `PixelBevelBox` (bevel borders and rivets rendered in `foregroundPainter`), woven Viridian emerald tabletop playmat, 32-Bit cel-shaded 6-color Poké Balls, upgraded evolution showcase, and 66 dp safe-zone adaptive Android launcher icon (`app/tool/gen_app_icon.py`).

## [2.6.0] – [2.6.3] - 2026-12-05 to 2026-12-06

### Added
- Initial **PokeZero-Uni v2** mobile engine (`iter 160`, NEON/AVX2 weight-stationary tiling, public-only decision seed).
- Trimmed high-resolution official Pokémon artwork pipeline (`app/tool/fetch_sprites.dart`), sculpted single-color Poké Ball domes, and clean supply bank layout.
- Same-species A/B evolution disambiguation and scrollable 4-tier priority evolution tracker.
- Self-hosted SHA-256 verified **in-app OTA updater** (`app/lib/state/app_updater.dart`, `app/tool/publish_ota.dart`) preserving solo saves and settings across upgrades.

## [2.1.0] – [2.5.1] - 2026-12-04 to 2026-12-05

### Added
- Pure-landscape Android tablet layout overhaul alongside thumb-friendly mobile portrait ergonomics.
- Original 3-stage 16-bit BGM & SFX (`app/tool/gen_audio.py`) plus 6-slot custom user audio picker (Android SAF).
- One-tap free evolution UX, net-VP evolution delta display, and independent "Fancy Effects" toggle.
- `ReliableFrameCodec` framing and serialized `RoomHost` turn dispatch for resilient cellular multiplayer.

### Fixed
- Compatibility with Android "Remove Animations" system setting (e.g., Xiaomi tablets) and `TableFxOverlay` lifecycle hardening (`v2.5.1`).

## [2.0.0] - 2026-12-03

### Added
- Ground-up **Flutter Android App (`app/`)** cross-verified against the TypeScript Golden Oracle across 5,479 deterministic multi-seed steps (`app/test/golden_parity_test.dart`).
- **Zero-server host-phone multiplayer**:
  - LAN / Hotspot authoritative WebSocket host with UDP auto-discovery.
  - Remote 4G/5G cellular rooms with live voice & optional camera via Agora free AppID-only testing mode, WeChat-friendly invite codes (`SPKM:...`), Android foreground keep-alive service, reconnect, and AI takeover.
- **Fair Information-Set Monte Carlo (ISMC) AI** running in background Dart Isolates with strict deck redaction.
- **PokeZero-Uni (`train/`)**: C++17 OpenMP + PyTorch Gumbel-AlphaZero MaxN 2P/3P/4P training stack and Dart Arena bridge.

## [0.4.0] - 2026-09-25

### Added
- Initial **TypeScript / React / Vite** digital implementation of the authentic 90-card *Splendor: Pokémon* ruleset (`src/`):
  - Pure functional rules engine (`createGame`, `legalMoves`, `applyAction`), 5-color Poké Balls + Master Ball, free end-of-turn Evolution, Rare & Legendary special lines, 18-point endgame trigger.
  - Single-screen desktop solo tabletop UI, persistent local save restore, heuristic AI, self-play simulation harness, and Node WebSocket online prototype (`server/`).

[2.8.0]: https://github.com/LeonJoeeee/splendor-pokemon/releases/tag/v2.8.0
[2.7.1]: https://github.com/LeonJoeeee/splendor-pokemon/compare/b3fd6dd...7504b46
[2.7.0]: https://github.com/LeonJoeeee/splendor-pokemon/compare/7fda2d2...b3fd6dd
[2.0.0]: https://github.com/LeonJoeeee/splendor-pokemon/compare/c28bd9c...a03a076
[0.4.0]: https://github.com/LeonJoeeee/splendor-pokemon/commits/c28bd9c^
