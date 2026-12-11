# MiliConfig v2.13.2 — Step 10

## Scope

This step corrects a critical false-positive in the previous quality/readiness
probes and hardens the Android Mihomo service against duplicate start intents.

## Probe routing correction

`MihomoVpnService` excludes the app package from its own VPN using
`addDisallowedApplication(packageName)`. That is intentional: native Mihomo
outbound sockets must not recursively enter the TUN they own. It also means an
app-originated `HttpClient` configured with `DIRECT` bypasses the VPN.

The earlier Step 7/8 probes used `DIRECT`; their success therefore did not
prove traffic traversed the selected Mihomo proxy. This step removes that
false-positive path. Both connectivity and periodic quality probes now use
`PROXY 127.0.0.1:7892`, the profile's local `mixed-port`, with no DIRECT fallback.
The local listener is protected by `allow-lan: false` and loopback binding.

## Android service lifecycle

Repeated START intents and sticky restarts are now guarded while the service is
already CONNECTING or CONNECTED, preventing a second `establish()` call and
competing TUN descriptors for the same session.

## Limits

This does not claim that a native Mihomo process crash can always be restarted
in-place, nor does it implement automatic Wi-Fi/cellular handover. Those require
verified native-core restart semantics and device-level validation. The service
continues to rely on Android's VpnService lifecycle and sticky restart behavior.

## Validation

- Added a unit test for the fixed local proxy directive and port.
- Flutter/Dart and Android Gradle toolchains are not available in this environment;
  Flutter tests, Kotlin compilation, APK build, and on-device routing tests remain
  unverified.
