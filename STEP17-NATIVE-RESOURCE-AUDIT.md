# Step 17 — Native resource ownership audit

## Scope

This step reviews the ownership and cleanup paths for the Android VPN services,
Xray/Mihomo native processes, Psiphon/Tor child processes, Browser Dialer WebView,
Activity executors, and update download cache.

## Changes

1. Native version subprocesses used by the diagnostics path now have a 5-second
   execution limit, a 500 ms graceful-stop window, a force-stop fallback, and a
   maximum 64 KiB captured output. This prevents a broken binary from hanging
   diagnostics or producing unbounded output in memory.
2. Activity-owned background executors cancel queued work on Activity teardown.
   VPN service executors, scheduled tasks, network callbacks, native TUN handles,
   child processes, and WebView teardown paths were also checked by a new static
   source audit.
3. APK update downloads are staged in unique temporary `.part` files. The final
   APK path is only replaced after the download has passed minimum-size,
   optional checksum, and ZIP-signature checks. Failed downloads remove their
   partial file and do not erase a previously verified APK.
4. Added `scripts/audit_native_resources.py` to CI and release gates.
5. Added updater regression tests for preserving an existing APK and cleaning
   partial artifacts.

## Validation performed

- `python3 scripts/check_android_release_contract.py` — PASS
- `python3 scripts/audit_vpn_lifecycle.py` — PASS
- `python3 scripts/audit_native_resources.py` — PASS
- Standalone Kotlin compile of the bounded native-process probe — PASS
- `bash -n scripts/prepare_android_gradle.sh` — PASS
- `node --check worker/worker.js` — PASS
- `node --check worker/worker.min.js` — PASS (syntax only; no minification claim)
- `node scripts/test_worker_protocol.mjs` — PASS (14 checks)
- CI/release YAML parse — PASS
- Android manifest and all resource XML parse — PASS
- CI/release workflow YAML parse — PASS

## Not run / not certified

- `flutter analyze` and `flutter test` — Flutter/Dart executables unavailable.
- Android Gradle unit tests, APK/AAB build, signing, emulator, and physical
  device tests — Android SDK/Gradle unavailable.
- Runtime heap/native allocation profiling, process count and file-descriptor
  monitoring, CPU/battery profiling, and 24-hour soak tests.
- VPN routing and IPv4/IPv6/DNS leak testing on a device.

The audit is a source-level ownership check, not proof of zero memory leaks or
production runtime stability.
