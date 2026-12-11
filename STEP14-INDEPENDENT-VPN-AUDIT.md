# Step 14 — Independent VPN Lifecycle and Routing Audit

Date: 2026-12-11  
Baseline: `Milinovpn-v2.13.2-release-readiness-step13-source.zip`

## Scope

This stage performs a source-level regression audit of the Android Mihomo service and adds a repeatable gate to both CI and the release workflow. It does not claim an Android runtime certification.

## Confirmed source contracts

1. The Android app package is excluded from its own VPN TUN. Its health checks therefore explicitly use the local Mihomo HTTP proxy at `127.0.0.1:7892`; the probe implementation does not have a DIRECT fallback.
2. Initial `CONNECTED` state is set only after provider nodes become available and both HTTPS download (GET) and upload (POST) probes succeed.
3. Network recovery uses a bounded retry policy, waits for providers, repeats the traffic probes, and fails closed if recovery is exhausted.
4. Service teardown calls the native TUN stop path and unregisters registered network callbacks.
5. The native `tunRunning` flag is reset in a `finally` block after `Clash.stopTun()`.

## Changes in Step 14

- Added `scripts/audit_vpn_lifecycle.py`, a static regression checker for the source contracts above.
- Added the checker to `.github/workflows/ci.yml` and `.github/workflows/release.yml`, alongside the existing Android release-contract checker.
- Added this audit report and a concise change log.
- No application version bump and no runtime behavior change were made in this audit-only stage.

## Validation performed

| Check | Result |
|---|---|
| `python3 scripts/check_android_release_contract.py` | PASS |
| `python3 scripts/audit_vpn_lifecycle.py` | PASS |
| `bash -n scripts/prepare_android_gradle.sh` | PASS |
| `node --check worker/worker.js` | PASS |
| `node --check worker/worker.min.js` | PASS (syntax only; fallback is not claimed to be minified) |
| `node scripts/test_worker_protocol.mjs` | PASS — 14 checks |
| Standalone `kotlinc` compilation of `TrafficVerificationPolicy`, `NetworkRecoveryPolicy`, `VerificationState` | PASS |
| Android manifest, network security config, FileProvider XML parse | PASS |
| Worker package JSON parse | PASS |
| Pubspec declared asset path scan | PASS — no missing paths |

## Findings and release blockers

- The source audit is structural. It cannot prove the OS routes packets as intended, that the local mixed port is bound at runtime, or that a real remote endpoint accepts the upload probe on all networks.
- `flutter analyze`, `flutter test`, Android Gradle unit tests, Android API compilation, APK/AAB packaging and signing were not run in this environment because Flutter/Dart, Android SDK and Gradle are unavailable.
- No emulator or physical Android device is attached. VPN revocation, force-stop/process death, Android 13–16 foreground-service behavior, Wi-Fi/mobile handover, IPv4/IPv6 packet capture, DNS leak behavior, and app/system proxy interactions remain unverified.
- A DNS-over-HTTPS request sent through the explicit proxy is not a system-wide DNS leak test. A packet-capture-based test is still required.
- GitHub Actions has not been executed from this archive. CI/release gates are configured but not remotely certified.

## Release decision

**Not certified for public production release.** Promote only after hosted CI passes and physical-device tests cover VPN permission revocation, process death, handover, real traffic, DNS, IPv4 and IPv6. The static audit must be treated as a regression guard, not as proof of leak freedom or production readiness.
