# Step 11 — Android Native Network Recovery

## Scope

This step adds an Android physical-network watcher to `MihomoVpnService` and a bounded
native TUN rebind routine for the Mihomo engine.

## Behavior

- Watches internet-capable, non-VPN networks through `ConnectivityManager`.
- Detects physical network arrival, loss and meaningful `LinkProperties` changes.
- Ignores VPN networks and serializes callback work on the service worker.
- Coalesces rapid handover events with a 2-second gate and a 1.2-second settling delay.
- When a physical network is available, stops the old Mihomo TUN and establishes a fresh
  Android TUN descriptor for the already-configured native core.
- Retries TUN rebinding at most three times with bounded 1s/2.5s delays.
- Keeps the service in CONNECTING while recovery is in progress; it never reports
  CONNECTED after a failed TUN rebind.
- Unregisters callbacks on stop, revoke, failure and service destruction.

## Safety boundaries

- The app package remains excluded from its own VPN so native control/probe sockets do not
  recursively enter the tunnel.
- No direct-network fallback is introduced by this recovery path.
- If no physical internet network remains, the existing TUN is not repeatedly restarted;
  the status changes to CONNECTING and a later physical-network arrival triggers recovery.
- This is a TUN lifecycle recovery, not proof that every remote proxy is reachable. The
  existing end-to-end connectivity probe remains responsible for confirming usable traffic.

## Validation

Added JVM unit coverage for bounded recovery attempts and retry delays. Device-level Wi-Fi ↔
mobile handover, process death, always-on VPN behavior, and leak prevention still require
Android instrumentation/manual testing.
