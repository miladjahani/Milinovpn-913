# MiliConfig v2.13.2 — Step 8: Connection Quality Monitor

## Scope
- Adds periodic HTTPS reachability samples while Mihomo is connected.
- Collects three independent HTTPS probe timings per sample and calculates average/min/max latency and packet-loss percentage.
- Reads the public egress IP through Cloudflare Trace and flags a change between consecutive successful readings.
- Runs once shortly after the connection is marked ready, then every 30 seconds.
- Shows the latest latency, loss and egress-IP stability in the home dashboard for active Mihomo sessions.
- Telemetry failures do not automatically stop an otherwise active VPN session.
- A generation guard prevents a late result from a previous session being applied after reconnect.

## Privacy and interpretation
- The egress IP is held in app memory only for comparison during the current session; it is not persisted.
- Probe requests contain no subscription URL, credentials or user content.
- The probe is a lightweight quality indicator, not a throughput/speed test. Three HTTPS requests cannot prove every destination is reachable or measure UDP quality.
- The app process makes ordinary sockets while Android's TUN is active; platform routing behavior still needs device-level verification.

## Validation
- Worker protocol regression: `node scripts/test_worker_protocol.mjs` (14 checks passed in the available environment).
- Flutter/Dart SDK was unavailable in the build environment; `dart format`, `flutter analyze`, `flutter test`, Android build and device-level network tests were not run.
