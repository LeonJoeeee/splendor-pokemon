# AGENTS.md

## Core need

The owner and three friends want to play *Splendor: Pokémon* effortlessly on Android phones—both offline solo against challenging computer opponents and remotely in four-player sessions over Chinese cellular networks with live voice and optional camera—without ever needing to boot a PC or maintain a game server, and without wrestling with cramped desktop-style layouts.

## Design Philosophy

- **Mobile-first portrait ergonomics over desktop density:** Cards, token picking, evolution cues, and player voice/video bubbles must fit a phone screen cleanly with thumb-friendly actions; full card details and payment breakdowns live in an on-demand action sheet rather than permanent sidebars.
- **Host-phone authority and zero self-hosted servers over multi-tenant security theater:** The room creator's phone is the authoritative referee; remote cellular connectivity uses managed free-tier RTC (AppID-only testing mode for a private friend group) rather than introducing a self-hosted token/game backend.
- **Fair information-set AI over deck-peeking shortcuts:** Computer opponents must decide strictly from publicly visible state and their own hand (never peeking at the real hidden top of `drawPile`), running off the UI thread so animations never hitch.
- **Public-repo asset and credential hygiene:** This repository is public; never commit copyrighted Pokémon card artwork, scanned physical fronts, or private RTC AppIDs. Fetch sprites into gitignored build-time directories and inject credentials at build/runtime.
- **Existing TypeScript engine as Golden Oracle:** Keep the root TypeScript engine intact and cross-verify the Dart mobile engine against deterministic multi-seed traces rather than trusting manual rule transcription.

## Commands

- Root reference web/engine: `npm test`, `npm run typecheck`, `npm run build`
- Mobile app (from `app/`):
  - Fetch offline sprites (gitignored): `dart run tool/fetch_sprites.dart`
  - Fetch PokeZero v3 model weights (gitignored): `dart run tool/fetch_model.dart`
  - Static analysis & tests: `flutter analyze && flutter test`
  - Android APK build: `flutter build apk --debug` / `flutter build apk --release`
- C++17 Golden Oracle check: `python3 train/scripts/run_golden_verify.py`
- On local dev hosts without global SDKs on `PATH`, user-space SDKs may live under `~/.local/share/sdks/{flutter,jdk17,android-sdk}`.

## Gotchas

- **Canonical vs. human discard:** `src/engine/moves.ts` enumerates only one canonical discard for AI search, whereas `applyAction` accepts any valid discard summing to `excess`. Host validation must validate via `applyAction`, never by checking membership in AI `legalMoves`.
- **Deck-order leakage via `rngSeed`:** `GameState.rngSeed` deterministically shuffles all five piles; network snapshots must use an explicit public allowlist excluding both `drawPile` contents and `rngSeed`.
- **Legacy AI deck peeking:** `src/ai/heuristic.ts` simulates candidate moves directly on authoritative `GameState`, revealing the real next `drawPile` card. Mobile AI and benchmarks must redact/determinize hidden piles first.
- **Crash-safe saves:** `shared_preferences` does not guarantee synchronous disk durability; persist solo saves and host checkpoints via atomic temp-file (`flush: true`) + rename.

## Where to look

- Official *Splendor: Pokémon* rules and open rule edge cases → `docs/RULES.md`
- Authoritative 90-card dataset → `src/data/cards.ts`
