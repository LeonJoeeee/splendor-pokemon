<div align="center">

# Splendor: Pokémon (璀璨宝石：宝可梦)

**Open-Source Digital Implementation of *Splendor: Pokémon***  
*32-Bit Neo-Retro Pixel Tabletop × On-Device PokeZero-Uni v3 AlphaZero AI × Zero-Server 4P Voice/Video Multiplayer*

[![CI](https://github.com/LeonJoeeee/splendor-pokemon/actions/workflows/ci.yml/badge.svg)](https://github.com/LeonJoeeee/splendor-pokemon/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/LeonJoeeee/splendor-pokemon?color=2ea043)](https://github.com/LeonJoeeee/splendor-pokemon/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Flutter](https://img.shields.io/badge/Flutter-Android%20Phone%20%26%20Tablet-02569B?logo=flutter)](app/README.md)
[![PokeZero](https://img.shields.io/badge/AI-PokeZero--Uni%20v3%20(2340%20Elo)-ff6b6b)](train/README.md)

[简体中文](README.md) | **English**

</div>

> ⚠️ **Unofficial Fan Project Disclaimer**: This is an **unofficial, non-commercial, open-source fan project** and is **not affiliated with, endorsed by, or sponsored by** Nintendo, Creatures Inc., GAME FREAK Inc., The Pokémon Company, Space Cowboys, or Asmodee. The MIT License applies solely to original source code, original procedural audio, and original self-play RL weights. No copyrighted Pokémon artwork or physical card scans are committed to this Git repository. See [`DISCLAIMER.md`](DISCLAIMER.md) and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

---

## Highlights

- **Mobile-First Portrait & Pure-Landscape Tablet UI (`app/`)**: Built in Flutter for effortless thumb play on phones and spacious tabletop ergonomics on tablets, featuring a **32-Bit Neo-Retro HD Pixel Tabletop** theme (`FusionPixel12-zh` SIL OFL font, woven Viridian emerald playmat, cel-shaded 6-color Poké Balls, one-tap Evolution showcase, 4-tier priority evolution tracker, and an independent "Fancy Effects" toggle).
- **5-Tier Elo-Calibrated Pokémon Trainer AI (Zero Deck Peeking, On-Device Inference)**:
  - Every AI tier decides strictly from publicly visible board state and its own hand (zero hidden `drawPile` or opponent blind-reserve peeking), running off the UI thread so animations never stutter.
  - Powered by a single **4.14 MB `PokeZero-Uni v3-DeepDistill` weight file** running in a zero-dependency C++17 native engine (online per-channel INT8 quantization + ARM64 `FEAT_DotProd` `vdotq_s32` / AVX2 kernels, intra-game exact DAG transposition table, 64-shard 8,192-slot public-state NN cache, and persistent 4-thread parallel `4×1,024 = 4,096`-sim search).
- **Host-Phone Authority & Zero Self-Hosted Servers (2–4P Multiplayer)**:
  - **LAN / Mobile Hotspot**: Built-in authoritative WebSocket server on the host phone + UDP auto-discovery for zero-config local sessions.
  - **Remote 4G/5G with Live Voice & Optional Camera**: Uses Agora's free AppID-only testing mode (no token server needed), one-tap invite codes (`SPKM:...`) so friends join without creating accounts, Android foreground keep-alive service, reconnect, and AI takeover.
- **Original 3-Stage 16-Bit Soundtrack & Custom Audio**: 4 procedural BGM tracks + 10 SFX ([`app/tool/gen_audio.py`](app/tool/gen_audio.py)) plus 6 custom Android SAF audio slots.
- **Tri-Engine Golden Oracle Parity (TS ↔ Dart ↔ C++17)**: The root TypeScript engine (`src/`) serves as the single authoritative rules oracle; both the Dart mobile engine (`app/`) and C++17 training engine (`train/cpp/`) are verified bit-for-bit against **5,479 deterministic multi-seed golden steps**.
- **Full Open-Source Gumbel-AlphaZero MaxN Training Stack (`train/`)**: Vectorized C++17/OpenMP 2P/3P/4P self-play pool, KataGo Playout Cap Randomization, `torch.compile` CUDA-Graph static-bucket inference (`+46%` throughput), FP16 (`PZ02`) export, and cross-engine Arena benchmarks.

---

## 5-Tier AI Ladder (Unified Bradley-Terry Elo Scale)

Calibrated across large-scale 2P/3P/4P seat-rotated matches from a single `4.14 MB` `pokezero_uni_v3.fp16.bin` model:

| Rank | ID | Calibrated Elo | Engine & Search Budget | Typical Latency | Notes |
| --- | --- | :---: | --- | :---: | --- |
| **Rookie (新手)** | `casual` | `~1000` | Rule-based greedy baseline | `< 5 ms` | Friendly entry tier for learning rules & evolution chains |
| **Trainer (训练家)** | `trainer` | `~1440` | Fair Information-Set MCTS (`ISMC-72`) | `~80 ms` | Lightweight determinized rollouts |
| **Gym Leader (馆主)** | `master` | `~1630` | Deep `ISMC-320` + CRN variance reduction | `~350 ms` | Pure-Dart ceiling; graceful fallback if neural weights are absent |
| **Elite Four (四天王)** | `eliteFour` | `~1990` | **PokeZero v3 pure neural policy (`1×0`)** | **`~2 ms`** | Single INT8 Transformer forward pass, zero tree search (`50.5%` 4P win rate vs. 3× Gym Leader) |
| **Champion (冠军)** | `champion` | `~2340` | **PokeZero v3 full search (`4×1,024 = 4,096`)** | `~0.6–1.5 s` | 4-thread parallel multi-world search + math early stopping (`74.5%` 4P win rate vs. 3× Gym Leader, `2.98×` parity) |

> **On-Device Fidelity**: ARM64 INT8 `SDOT` inference matches FP32 PyTorch on **`32/32`** Top-1 actions with **`0.140%`** mean absolute win-probability error (`0.627%` max).

---

## Quick Start

### Install Pre-Built Android APK (`arm64-v8a`)

1. Download `splendor-pokemon-v2.8.0-arm64-v8a.apk` from [**GitHub Releases (`v2.8.0`)**](https://github.com/LeonJoeeee/splendor-pokemon/releases/tag/v2.8.0) and verify against `SHA256SUMS.txt`.
2. Play offline 2–4P against all 5 AI tiers immediately, or host LAN / remote 4G/5G sessions with friends.

### Build the Android App From Source

Prerequisites: Flutter `stable` (Dart `>= 3.14`), JDK 17, Android SDK + NDK (for compiling `libpokezero_mobile.so`).

```bash
git clone https://github.com/LeonJoeeee/splendor-pokemon.git
cd splendor-pokemon/app

# 1. Fetch 56 trimmed Pokémon official illustrations into gitignored assets/sprites/
dart run tool/fetch_sprites.dart

# 2. Fetch the 4.14 MB original PokeZero-Uni v3 weights into gitignored assets/models/ (SHA-256 verified)
#    (Optional: skipping this still builds cleanly; Elite Four & Champion gracefully fall back to ISMC-320)
dart run tool/fetch_model.dart

# 3. Static analysis & full test suite (5,479-step TS/Dart Golden Oracle, AI, UI, multiplayer)
flutter pub get
flutter analyze && flutter test

# 4. Build an arm64-v8a Release APK
flutter build apk --release --target-platform android-arm64
```

> See [`app/README.md`](app/README.md) for custom release signing (`key.properties`), x86_64 emulator tips, and self-hosted OTA publishing (`tool/publish_ota.dart`).

### Remote 4G/5G Multiplayer Setup (Zero Server)

1. Create a free **Testing Mode (AppID-only, no App Certificate)** project in the [Agora Console](https://console.agora.io/).
2. In the app, go to **Remote Room**, paste the AppID, and create a room.
3. Tap **Copy Invite Code** (`SPKM:...`) and share privately with up to 3 friends — guests paste the code and join directly without creating Agora accounts.

### Run the Web Reference App (TypeScript / React / Vite)

```bash
npm ci
npm run sprites    # Optional: fetch sprites into public/sprites/
npm run dev        # Dev server at http://localhost:5173
npm test           # Engine & UI unit tests
npm run typecheck && npm run build
```

### Run C++17 Golden Verification & PokeZero RL Training

```bash
# Zero-dependency TS <-> C++17 5,479-step Golden Oracle check (g++ & Python 3 only)
python3 train/scripts/run_golden_verify.py

# Full CPU-only PyTorch pipeline tests
pip install -r train/requirements.txt
pytest train/tests/
```

> See [`train/README.md`](train/README.md) for full GPU training recipes, CUDA-Graph acceleration, FP16 (`PZ02`) export, and Bradley-Terry Elo arena evaluation.

---

## Architecture & Repository Layout

```mermaid
flowchart LR
  TS["src/ TypeScript<br/>Golden Oracle Engine<br/>90 Cards + Web UI"]
  Dart["app/ Flutter + Dart<br/>Android Phone & Tablet App<br/>LAN/Agora Net + Fair ISMC"]
  CPP["train/ C++17 + PyTorch<br/>Gumbel-AlphaZero MaxN<br/>2P/3P/4P Self-Play Stack"]
  MobileCPP["app/.../cpp/pokezero_mobile.cpp<br/>ARM64 NEON INT8 SDOT / AVX2<br/>4-Thread Native FFI Engine"]

  TS -- "tool/sync_cards.dart<br/>5,479-step parity" --> Dart
  TS -- "gen_cpp_cards.py<br/>run_golden_verify.py" --> CPP
  CPP -- "export_fp16_bundle()<br/>PZ02 4.14 MB weights" --> MobileCPP
  MobileCPP -- "dart:ffi" --> Dart
```

```text
splendor-pokemon/
├── app/                     # Flutter Android Phone & Tablet App (v2.8.0)
│   ├── android/.../cpp/     #   pokezero_mobile.cpp (C++17 INT8 SDOT/AVX2 inference)
│   ├── assets/              #   Original 16-bit audio & SIL OFL pixel font (sprites/models gitignored)
│   ├── lib/                 #   Dart engine, 5-tier AI, LAN/Agora multiplayer, OTA updater, pixel UI
│   ├── test/                #   88 unit/widget tests + 5,479-step TS/Dart golden trace fixture
│   └── tool/                #   fetch_sprites.dart / fetch_model.dart / publish_ota.dart / gen_audio.py
├── src/                     # Root TypeScript pure-functional Golden Oracle & desktop Web UI
├── train/                   # PokeZero-Uni C++17/OpenMP + PyTorch Gumbel-AlphaZero MaxN stack
├── docs/                    # Authoritative rules (RULES.md) & historical design/web-net docs
├── CHANGELOG.md             # Full release history (v0.4.0 → v2.8.0)
├── CONTRIBUTING.md          # Developer workflow & invariants
├── DISCLAIMER.md            # Unofficial fan project & IP notice
├── THIRD_PARTY_NOTICES.md   # Third-party open-source attributions
└── SECURITY.md              # Threat model & vulnerability reporting
```

---

## Rules Overview (*Splendor: Pokémon*)

Full verified ruleset in [`docs/RULES.md`](docs/RULES.md) (in Chinese):

- **Poké Ball Tokens**: 5 colored balls (Red / Blue / Black / Pink / Yellow; 4/5/7 per color for 2/3/4 players) + **5 Master Balls** (wild). Hand limit is 10 tokens at end of turn.
- **90 Pokémon Cards**: 35 Stage 1 / 30 Stage 2 / 15 Stage 3 / 5 Rare / 5 Legendary. Display shows 4 cards per normal stage + 1 Rare + 1 Legendary.
- **Main Turn Action (choose 1)**: Take 3 different colored balls / Take 2 same-color balls (supply ≥ 4) / Reserve 1 normal card + take 1 Master Ball (max 3 reserved; Rare & Legendary cannot be reserved) / Catch (buy) 1 Pokémon.
- **Free Evolution (replaces Nobles)**: Up to once per turn after the main action, if your permanent bonuses meet the printed evolution requirement (no tokens spent!), freely replace a Stage 1/2 Pokémon with its matching next evolution on the board (and your reserved hand where configured).
- **Rare & Legendary Lines**: Purchased like normal cards, require at least 1 real Master Ball token, cannot be reserved or evolved, and grant **2 permanent bonuses** (Rare: 0 VP, Legendary: 2 VP).
- **Endgame**: First player to **18 VP** triggers the final round so all players take equal turns; highest VP wins (tie-breakers: most evolutions, then most Pokémon caught).

---

## Contributing & Community

Contributions are welcome! Please read [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md) first:

- **Questions & Discussions**: [GitHub Discussions](https://github.com/LeonJoeeee/splendor-pokemon/discussions)
- **Bug Reports & Feature Requests**: [Issue Templates](https://github.com/LeonJoeeee/splendor-pokemon/issues/new/choose)
- **Release History**: [`CHANGELOG.md`](CHANGELOG.md)

## License

Original source code, original procedural audio, and original self-play model weights are licensed under the [**MIT License**](LICENSE). See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) and [`DISCLAIMER.md`](DISCLAIMER.md) for bundled font and external asset notices.
