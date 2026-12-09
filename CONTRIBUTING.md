# Contributing to Splendor: Pokémon

Thank you for your interest in contributing! This repository contains three tightly synchronized stacks built around a single **Golden Oracle** rules engine:

| Directory | Stack | Role |
| --- | --- | --- |
| `src/` | TypeScript / React / Vite | Authoritative rules Golden Oracle (`src/engine/`), 90-card dataset (`src/data/cards.ts`), and desktop Web UI |
| `app/` | Flutter / Dart / C++17 (NDK) | Primary Android phone & tablet client (`v2.8.0`), zero-server LAN/Agora multiplayer, 32-Bit pixel tabletop UI, and native ARM64 NEON/AVX2 PokeZero inference |
| `train/` | C++17 (OpenMP) / PyTorch | Unified 2P/3P/4P Gumbel-AlphaZero MaxN training pipeline, self-play pool, FP16 (`PZ02`) exporter, and Arena benchmarks |

## Core Invariants (Please Read First)

1. **Single Source of Truth (Golden Oracle Parity)**:
   - Never hand-edit `app/lib/data/cards.dart` or `train/cpp/cards_data.hpp` independently. Update [`src/data/cards.ts`](src/data/cards.ts) first, then sync from the repository root:
     ```bash
     (cd app && dart run tool/sync_cards.dart)
     python3 train/scripts/gen_cpp_cards.py
     ```
   - Any rules change in `src/engine/` must regenerate the 5,479-step multi-seed golden trace fixture (`npx tsx app/tool/export_golden_traces.ts`) and keep **TS (`src/`) ↔ Dart (`app/`) ↔ C++17 (`train/cpp/`)** bit-exact (`flutter test` and `python3 train/scripts/run_golden_verify.py`).
2. **Fair Information-Set AI (No Deck Peeking)**:
   - AI players in `app/` and `train/` must decide strictly from publicly visible state and their own reserved hand. Hidden `drawPile` card order, `rngSeed`, and opponent blind-reserved card IDs must never leak into AI search or network snapshots.
3. **Public Repository Hygiene**:
   - **Never commit** copyrighted Pokémon artwork (`app/assets/sprites/*.png`, `public/sprites/`), physical card scans, trained binary weights (`*.fp16.bin`, `*.pt`), compiled `.apk`/`.so` binaries, or private Agora AppIDs / Tailscale IPs.
   - Fetch sprites locally via `dart run tool/fetch_sprites.dart` (or `npm run sprites`) and model weights via `dart run tool/fetch_model.dart`.

## Development Setup & Verification

### 1. Root TypeScript Engine & Web UI
```bash
npm ci
npm test
npm run typecheck
npm run build
```

### 2. Flutter Android/Tablet App (`app/`)
```bash
cd app
flutter pub get
dart run tool/fetch_sprites.dart   # optional for UI runs; tests work without sprites
dart run tool/fetch_model.dart     # optional; downloads PokeZero v3 weights with SHA-256 check
flutter analyze
flutter test
```

### 3. C++17 Engine & PokeZero RL Stack (`train/`)
```bash
# Verify TS <-> C++17 5,479-step Golden Oracle parity & card sync (requires g++ & Python 3)
python3 train/scripts/run_golden_verify.py

# Full Python/PyTorch unit & pipeline tests (CPU-only, requires train/requirements.txt)
pip install -r train/requirements.txt
pytest train/tests/
```

## Pull Request Workflow

1. Fork the repository and create a feature branch from `main` (e.g. `feat/my-improvement` or `fix/my-bug`).
2. Keep PRs focused and small where possible. Update relevant documentation (`README.md`, `README_EN.md`, `CHANGELOG.md`, `docs/RULES.md`) when behavior changes.
3. Run the relevant checks above locally before opening a PR.
4. Fill out the PR template checklist and link any related issue. All required CI checks (`test`, `flutter-app`, `train-cpp`) must pass before merging.

## Commit Style

We use concise [Conventional Commits](https://www.conventionalcommits.org/):
- `feat(app): ...`, `fix(engine): ...`, `perf(ai): ...`, `docs: ...`, `chore(ci): ...`

## Community

- Questions, gameplay discussion, or ideas: open a [GitHub Discussion](https://github.com/LeonJoeeee/splendor-pokemon/discussions).
- Bug reports and concrete proposals: use our [Issue Templates](https://github.com/LeonJoeeee/splendor-pokemon/issues/new/choose).
- Please follow our [Code of Conduct](CODE_OF_CONDUCT.md).
