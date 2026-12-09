## Summary

<!-- Briefly describe what this PR changes and why. -->

Closes #

## Verification

<!-- Check all that apply and paste concise test evidence. -->
- [ ] `npm test && npm run typecheck && npm run build` (if `src/`, `server/`, or `scripts/` changed)
- [ ] `cd app && flutter analyze && flutter test` (if `app/` changed)
- [ ] `python3 train/scripts/run_golden_verify.py` (if rules, `cards.ts`, or `train/cpp/` changed)
- [ ] `pytest train/tests/` (if `train/pokezero/` changed)

## Open-Source Hygiene Checklist

- [ ] Zero copyrighted Pokémon artwork, physical card scans, or compiled `.apk` / `.fp16.bin` / `.so` binaries added to Git
- [ ] Zero private Agora AppIDs, personal IP addresses, or hardcoded local filesystem paths committed
- [ ] Rules / dataset changes preserve TS ↔ Dart ↔ C++17 Golden Oracle parity and Fair Information-Set AI (no hidden deck peeking)
