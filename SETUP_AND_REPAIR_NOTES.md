# Milinovpn 2.13.2 – repair branch notes

## Build prerequisites
- Flutter/Dart versions satisfying `pubspec.yaml` (Dart >= 3.13.5).
- Node.js 20+ and npm for the Cloudflare Worker bundle.
- Android SDK/JDK 21 for Android builds.

## Prepare generated assets
Run from the repository root:

```bash
bash scripts/setup_assets.sh
flutter pub get
```

The Tor bridge asset is intentionally an empty valid JSON placeholder. Fetch live bridges only with `scripts/fetch_tor_bridges.sh`; the placeholder does not claim to contain relays. `worker/worker.min.js` is checked in as a source-identical development fallback; CI runs the Terser minifier and uses the generated output.

## Android release signing
Provide `android/key.properties` and the referenced release keystore for a signed release. For local-only experiments, the debug signing opt-in is `-PallowDebugReleaseSigning=true`; do not distribute artifacts signed with the debug key.

## Implemented in this repair branch
- Added active-engine-aware local proxy port selection (Xray 10808 / Mihomo 7892).
- Added Mihomo VPN permission validation in Dart and native Android entry point.
- Retain the engine selected at connection start for Android disconnect and event routing.
- Added Mihomo Quick Settings tile state/listener and start/stop handling.
- URL-encode LAN proxy credentials.
- Added per-process secret for desktop Mihomo external controller and authenticated controller requests.
- Hardened VLESS header parsing for fragmented/short headers and serialized WebSocket setup writes.
- Added trailing-slash normalization for the DoH path and a deploy-time option to disable third-party fallback IPs.
- Added WinINet settings refresh and stale loopback proxy recovery.
- Added active-port and proxy-credential tests.

## Validation limits
This environment does not have Flutter or Dart installed. Run `flutter analyze` and `flutter test` in CI or a Flutter SDK environment. The Node Worker syntax check and offline protocol suite can be run with:

```bash
node --check worker/worker.js
node scripts/test_worker_protocol.mjs
```
