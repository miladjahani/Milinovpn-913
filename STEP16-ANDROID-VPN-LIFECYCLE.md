# Step 16 — Android VPN service lifecycle hardening

## Scope

This step hardens the Android Xray (`MiliVpnService`) and Mihomo
(`MihomoVpnService`) service command lifecycle. It does not claim that Android
can restart an app after a user Force Stop or silently restore a revoked VPN
permission.

## Changes

- A STOP command is always delivered, even when the published state still says
  `DISCONNECTED`. The state is updated by a worker and can lag behind a START
  command already queued for execution.
- Both services share `VpnLifecyclePolicy` to allow a new native start only
  from a clean `DISCONNECTED` state when no stop has been requested.
- Monotonic command generations invalidate stale queued work. A delayed STOP
  cannot tear down a newer START that arrived while cleanup was waiting on the
  serialized worker.
- Duplicate START commands are ignored while the service is connecting,
  connected, or disconnecting. This prevents a second TUN/core startup during a
  transition.
- VPN permission revocation sets the cancellation flag and dispatches teardown.
  The Xray service also stops a pending Psiphon/Tor exit process immediately so
  its startup wait can unwind.
- Worker dispatch during stop/revoke handles an already-shutdown executor
  without crashing the service callback.
- Mihomo teardown removes its foreground notification when the service is
  destroyed.

## Android platform boundaries

- A user Force Stop places the app in the stopped state; the app cannot promise
  automatic self-restart until the user launches it again.
- Revoking the VPN permission requires the user to grant it again before a new
  VPN session can be established.
- Android may restart a `START_STICKY` service after process reclamation, but
  this is system-controlled and is not guaranteed in every device/OEM state.
- The Xray service advertises Android Always-on VPN support in the manifest.
  Mihomo is a separate service and is not advertised as an Always-on provider.

## Validation performed

- `python3 scripts/check_android_release_contract.py` — PASS
- `python3 scripts/audit_vpn_lifecycle.py` — PASS
- Standalone Kotlin compile and execution of `VpnLifecyclePolicy` — PASS (11
  assertions)
- `node scripts/test_worker_protocol.mjs` — PASS (14 checks)
- Android manifest XML and CI/release workflow YAML parse — PASS
- `git diff --check` — PASS

## Not run / not certified

- Flutter analyze/tests and Android Gradle unit tests or APK/AAB build
- Android emulator or physical-device lifecycle tests
- Real Force Stop, process reclamation, reboot, VPN permission revocation,
  Android Always-on, or OEM battery-management tests
- Packet capture, IPv4/IPv6 leak tests, DNS leak tests, or traffic continuity
  verification under actual Wi-Fi/mobile handover

Static source checks and policy assertions do not prove Android runtime behavior.
