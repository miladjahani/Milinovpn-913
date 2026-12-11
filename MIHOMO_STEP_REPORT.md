# MiliConfig Mihomo repair — step 3

## Changes

- The generated global `MILI` selector no longer inserts `DIRECT` as its first/default choice. It is provider-first and fails closed if no subscription node is available.
- Android Mihomo no longer reports `CONNECTED` immediately after creating the TUN descriptor. It polls the core's `getProxies` response for up to 45 seconds and requires at least one actual outbound proxy node before reporting success.
- If no real node appears, the service tears down the tunnel and returns an actionable error instead of showing a false connected state.
- Added a Dart regression test asserting that the generated global group does not contain `DIRECT` and still references the subscription provider.

## Validation

- `node scripts/test_worker_protocol.mjs`: 14 checks passed.
- `node --check worker/worker.js`: passed.
- `node --check worker/worker.min.js`: passed.
- Flutter/Dart SDK is unavailable in this environment, so `flutter analyze` and `flutter test` were not run.
- This project copy has no Gradle wrapper, and a full Android/Kotlin build was not run. Device-level provider download, Clash YAML compatibility, and live traffic tests remain outstanding.

## Scope

This change addresses two confirmed source-level causes of misleading Mihomo connection status and direct-route selection. It does not prove that a particular remote subscription URL returns valid Clash YAML; that still requires testing against the actual endpoint and provider logs.
