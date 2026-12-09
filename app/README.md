# Splendor: Pokémon — Flutter Android & Tablet App (`app/`)

Mobile-first portrait phone & pure-landscape tablet client for **Splendor: Pokémon** (`v2.8.0`), featuring:
- Pure-Dart rules engine cross-verified bit-for-bit against the root TypeScript Golden Oracle (`5,479` steps)
- Zero-dependency C++17 native inference engine (`android/app/src/main/cpp/pokezero_mobile.cpp`) with ARM64 `FEAT_DotProd` INT8 `SDOT` / AVX2 acceleration and 4-thread parallel search
- Zero-server multiplayer: LAN/Hotspot authoritative WebSocket host + UDP discovery, and remote 4G/5G sessions with live voice & optional camera via Agora AppID-only testing mode
- 32-Bit Neo-Retro HD Pixel Tabletop UI, original 3-stage 16-bit BGM/SFX + 6-slot SAF custom audio, crash-safe atomic solo saves, and SHA-256 verified self-hosted OTA updates

---

## Prerequisites

- **Flutter** `stable` channel (Dart SDK `>= 3.14.0`)
- **JDK 17**
- **Android SDK** (`compileSdk 37`, `minSdk 24`) & **Android NDK** + **CMake 3.22.1+** (for compiling `libpokezero_mobile.so`)

---

## Quick Start

```bash
cd app
flutter pub get

# 1. Fetch 56 trimmed official Pokémon sprites into gitignored assets/sprites/
dart run tool/fetch_sprites.dart

# 2. Fetch the 4.14 MB PokeZero-Uni v3 neural weights into gitignored assets/models/
#    (Optional: skipping this builds cleanly; Elite Four & Champion gracefully fall back to ISMC-320)
dart run tool/fetch_model.dart

# 3. Static analysis & full test suite
flutter analyze
flutter test

# 4. Build arm64-v8a Release APK
flutter build apk --release --target-platform android-arm64
```

### Native Engine Verification on Linux Host (Optional)

If you have `g++` installed on Linux and want to run the native C++ FFI + INT8 Golden parity tests (`POKEZERO_REQUIRE_NATIVE=1`), build `libpokezero_mobile.so` for host testing and run:

```bash
g++ -std=c++17 -O3 -march=native -Wall -Wextra -Werror -shared -fPIC \
  -I../train/cpp android/app/src/main/cpp/pokezero_mobile.cpp \
  -o /tmp/libpokezero_mobile.so -lm -pthread

POKEZERO_TEST_LIB=/tmp/libpokezero_mobile.so \
POKEZERO_TEST_MODEL=assets/models/pokezero_uni_v3.fp16.bin \
POKEZERO_REQUIRE_NATIVE=1 \
flutter test
```

---

## Build Configuration Notes

### Custom Release Signing (Optional)

By default, release builds fall back to debug signing so any contributor can compile an installable APK immediately. To sign with your own release keystore, create a gitignored `app/android/key.properties`:

```properties
storePassword=your-store-password
keyPassword=your-key-password
keyAlias=your-key-alias
storeFile=/absolute/path/to/release-keystore.jks
```

### Target ABI (`arm64-v8a` vs. Emulators)

`app/android/app/build.gradle.kts` defaults `ndk.abiFilters` to `arm64-v8a` so release APKs stay compact and exclude unused `armeabi-v7a` / `x86_64` Agora native libraries. If you run on an `x86_64` Android emulator, pass `abiFilters` via Flutter's `--android-project-arg` (use `;` instead of `,` when listing multiple ABIs, since Flutter's CLI splits commas):

```bash
flutter run --android-project-arg=abiFilters=x86_64
# or multiple ABIs:
flutter run --android-project-arg="abiFilters=arm64-v8a;x86_64"
```

---

## Utility Tools (`app/tool/`)

| Script | Purpose |
| --- | --- |
| `dart run tool/fetch_sprites.dart [--force]` | Downloads and losslessly square-trims the 56 Pokémon artwork PNGs into gitignored `assets/sprites/` |
| `dart run tool/fetch_model.dart [--url URL] [--force]` | Downloads `pokezero_uni_v3.fp16.bin` from GitHub Releases, verifies SHA-256, and prunes older weight files |
| `dart run tool/sync_cards.dart` | Regenerates `lib/data/cards.dart` from the authoritative root `../src/data/cards.ts` |
| `dart run tool/publish_ota.dart --apk <file> --out-dir <dir> --version-name <x.y.z> --version-code <int>` | Stages a release APK + SHA-256 `latest.json` manifest for self-hosted LAN/Tailscale/HTTPS OTA updates |
| `python3 tool/gen_audio.py` | Regenerates the 100% original 16-bit BGM & SFX assets in `assets/audio/` |
| `python3 tool/gen_app_icon.py` | Regenerates the procedural 32-Bit pixel Poké Ball Android adaptive launcher icons |
| `dart run tool/benchmark_ai.dart` | Runs standalone pure-Dart / FFI AI benchmarks across tiers |
