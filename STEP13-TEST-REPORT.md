# Step 13 — Test Report

Date: 2026-12-11
Source baseline: `Milinovpn-v2.13.2-security-audit-step12-source.zip`

## Passed in this execution environment

| Check | Result | Notes |
|---|---|---|
| `python3 scripts/check_android_release_contract.py` | PASS | VPN service visibility/permission, FileProvider exposure, loopback-only cleartext, pinned Gradle URL and release gates |
| `bash -n scripts/prepare_android_gradle.sh` | PASS | Shell syntax only; script execution requires installed Gradle and Flutter-generated `android/local.properties` |
| `node --check worker/worker.js` | PASS | Worker syntax |
| `node --check worker/worker.min.js` | PASS | Checked-in fallback syntax; this file is not claimed to be minified |
| `node scripts/test_worker_protocol.mjs` | PASS | 14 protocol checks passed |
| `kotlinc .../TrafficVerificationPolicy.kt -d ...` | PASS | Production Kotlin policy source compiles independently |
| XML parse | PASS | Android manifest, network security config and FileProvider paths |
| JSON parse | PASS | `worker/package.json` |
| Pubspec asset path scan | PASS | 10 declared asset entries checked; no missing paths |
| Version parity | PASS | pubspec 2.13.2 matches `lib/version.dart` 2.13.2 |

## Not run / not certified

- `flutter analyze` and `flutter test`: Flutter and Dart executables are absent.
- `:app:testDebugUnitTest`, Android Kotlin compilation against Android/Flutter/Mihomo APIs, APK/AAB builds and APK signature inspection: Android SDK/NDK and Gradle are absent; the source archive also omits generated Gradle wrapper binaries. The release workflow now bootstraps the wrapper and runs the native test task on GitHub Actions, but that workflow has not been executed in this environment.
- Go module tests: attempted `cd scanner && go test ./...`; Go 1.23.2 tried to download the repository-required Go 1.27.0 toolchain, then failed because DNS/network access to `proxy.golang.org` is unavailable.
- Physical-device tests: no Android emulator/device is attached. VPN revocation, process death, foreground-service behavior, network handover, real traffic, DNS and IPv6 leak tests remain unverified.
- GitHub Actions workflow execution and signed release publication: not run.

## Interpretation

A passing static contract check is not an Android build. The stage improves release automation and creates a test gate, but it does not establish that the current source compiles or that VPN behavior is production-safe. Do not publish a production APK until the hosted workflow passes and physical-device validation is completed.
