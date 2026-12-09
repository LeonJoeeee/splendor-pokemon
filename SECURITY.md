# Security Policy

## Supported Versions

| Version | Supported |
| --- | --- |
| `v2.8.x` (Android/Tablet App + PokeZero-Uni v3) | Yes |
| `v0.4.x` (Web Reference Engine on `main`) | Best-effort security fixes |
| `< v2.8.0` | Upgrade to latest release |

## Security Model & Non-Goals

Understanding the intended threat model helps distinguish real vulnerabilities from deliberate design boundaries:

- **Private friend-group multiplayer**: Remote 4G/5G sessions intentionally use **Agora AppID-only testing mode** supplied by the host at runtime (encoded into room invite codes `SPKM:...` shared privately with friends) so players never need to host a token server. Do **not** commit real Agora AppIDs or private server IPs to this repository, and do not publish invite codes containing your AppID in public forums.
- **Host-phone authority & fair hidden information**: The room host runs authoritative rule validation via `applyAction` and strips hidden `drawPile` card orders, opponent blind-reserved card IDs, and `rngSeed` from public snapshots. Any bug that leaks hidden deck order, bypasses host move validation, or crashes the host via malformed network frames is considered a real security/integrity issue.
- **Self-hosted OTA updater**: The optional in-app updater (`app/lib/state/app_updater.dart`) enforces SHA-256 verification on downloaded APKs before invoking Android's `FileProvider` package installer, and never hardcodes any default server URL.

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues.

1. Use GitHub's **Security Advisories** ("Report a vulnerability") on this repository if available, or contact `@LeonJoeeee` directly via GitHub.
2. Include reproduction steps, affected component (`app/`, `src/`, `server/`, or `train/`), and potential impact.
3. We aim to acknowledge reports within 7 days and coordinate a fix before public disclosure.
