# Step 15 — Operational resilience and cancellable startup

## Scope

This step hardens the Android Mihomo service's stop behavior while it is waiting
for external proxy providers. Previously, the provider-readiness loop could
continue for up to its full timeout after the user requested Stop, because the
service queued teardown behind the same single-thread worker.

## Changes

- `MihomoCore.awaitUsableProxyNodes` now accepts a cancellation predicate and
  checks it on every polling iteration.
- Initial connection startup passes the service stop flag. If Stop arrives
  during provider loading, startup exits through the normal teardown path
  instead of reporting a provider failure.
- Network-handover recovery also passes the stop flag and stops recovery before
  performing another traffic probe or retry.
- Added the pure Kotlin `MihomoWaitPolicy` and unit tests for deadline and
  cancellation behavior.
- Extended the static VPN lifecycle audit so CI/release checks enforce the
  cancellation contract.

## Validation boundary

The policy and source-contract checks are deterministic source-level checks.
They do not emulate Android's `VpnService`, native Mihomo, the OS VPN permission
revoke callback, real Wi-Fi/mobile transitions, force-stop, or packet routing.
No claim of device-level verification or DNS/IP leak freedom is made here.
