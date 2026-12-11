# Milinovpn 2.13.2 repair branch – status report

Base: original Milinovpn v2.13.1 source ZIP supplied in this conversation.
Version: 2.13.2+40.

## Implemented in this source package

### Build/assets/CI
- Added a valid `assets/tor/bridges.json` placeholder and `scripts/setup_assets.sh`.
- Added `worker/worker.js` as a bundled development fallback and `CloudflareApi` fallback from `worker.min.js` to `worker.js`.
- Added `worker/worker.min.js` as a source-identical development fallback. It is not minified in this local package because npm dependency installation timed out in this environment; CI runs Terser to produce the real minified artifact.
- Added Node WebCrypto fallback in the protocol test script.
- Updated CI to build Worker assets, run Worker protocol tests and Go module tests, then run strict `flutter analyze` and `flutter test`.
- Release signing no longer silently falls back to the debug key; debug signing requires explicit `-PallowDebugReleaseSigning=true`, and release tasks otherwise fail closed.

### Engine/ports/VPN
- Added `AppState.activeProxyPort` (Xray 10808 / Mihomo 7892), wired it into the Cloudflare tunnel client and selected network tools.
- Retained `_activeEngine` across a connection so Android disconnect and event routing do not depend on a mutable engine setting.
- Added Android Mihomo VPN permission validation in Dart and `MainActivity` before starting the service. Mihomo's current Android service always creates a TUN descriptor, so it requires VPN permission even when the app's general proxy-mode preference is selected.
- Extended Quick Settings tile state/listeners and controls to handle Mihomo as well as Xray.
- URL-encoded local proxy username/password components.

### Security/networking
- Added a per-process random secret to desktop Mihomo's external controller config and Bearer authentication to desktop controller requests.
- Hardened VLESS header parsing for truncated IPv4/domain/IPv6 payloads, serialized initial WebSocket stream processing and added fragmented-header handling for VLESS/Trojan.
- Normalized trailing slashes for the DoH path.
- Added `allowThirdPartyProxyFallback` to Worker ENV generation so deployments can disable the default third-party proxy IP fallback (`dpf: false`). The app UI toggle for this option is not yet implemented.
- Added APK SHA-256 verification when GitHub release metadata contains a `SHA256SUMS` asset.

### Desktop/lifecycle/localization
- Deferred Windows elevation until the user initiates whole-system mode; privilege state is checked from the actual Windows token.
- Added WinINet settings-change/refresh notifications after Windows proxy updates and stale loopback proxy recovery on startup.
- Disposed AppState ValueNotifiers and limited LAN IP polling to when LAN sharing is enabled.
- Extended async lifecycle guards in Cloudflare account removal, DNS asset loading/custom-server dialog, fragment deletion, About link/update flows, log copy, and Mihomo route selection after persistence awaits.
- The mounted audit is incremental, not yet certified exhaustive across every UI callback.
- Added `locale` and `supportedLocales` to MaterialApp; Flutter's default localization delegates remain in use.
- Replaced selected silent catch blocks with debug logging.

### Tests added/updated
- Local proxy credential escaping tests.
- Active proxy port tests for Xray and Mihomo.
- Desktop Mihomo controller secret config test.
- Worker tests for fragmented VLESS/Trojan headers and truncated VLESS addresses.

## Validation performed in this environment

- `bash -n scripts/setup_assets.sh`: passed.
- `node --check worker/worker.js`: passed.
- `node --check worker/worker.min.js`: passed (the checked-in development fallback is source-identical, not minified).
- `node scripts/test_worker_protocol.mjs`: **14 checks passed**.
- Pubspec asset path existence check: passed (10 declared asset paths checked; none missing).
- Version consistency check: pubspec 2.13.2+40 and desktop version 2.13.2.

## Not validated / remaining work – do not treat as production-ready

- Flutter and Dart SDK are not installed in the execution environment. `flutter analyze` and the full `flutter test` suite could not be run. Therefore zero-warning/zero-error acceptance is **not certified**.
- Go tests could not run because the source modules request Go 1.27.0 and the environment could not download that toolchain (network/DNS unavailable).
- Android Gradle build, Kotlin compilation, Windows/Linux desktop build, device VPN tests and WinINet runtime tests were not run.
- The complete localization sweep for all hard-coded strings in the named UI pages and full Arabic/Turkish/Russian/Chinese dictionary completion remain outstanding.
- A complete `mounted` audit for all async UI callbacks remains outstanding; this step fixed additional concrete gaps but did not prove every callback safe.
- A dedicated Android integration test for disconnecting the original engine after changing the selected engine remains outstanding; the lifecycle tracking change is implemented, but the full behavior needs Flutter/platform tests.
- The default-proxy-fallback disable option is exposed in ENV generation but has no user-facing settings control yet.
- The setup script creates/builds the assets but real Tor bridges still require explicitly running `scripts/fetch_tor_bridges.sh`.

Run on a Flutter 3.47.7 / Dart 3.13.5+ machine:

```bash
bash scripts/setup_assets.sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
```

Then build and test Android/Desktop targets and exercise Xray↔Mihomo switching, Quick Settings, network changes, and whole-system proxy recovery on real devices.
