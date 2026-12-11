# MiliConfig v2.13.2 — Step 12: Security and End-to-End Verification

## Scope

This step makes Android's native Mihomo service withhold `CONNECTED` until actual
bidirectional HTTPS traffic has passed through the local Mihomo mixed port. It also
adds an opt-in Dart security diagnostic that is explicitly pinned to that same proxy.

## Native connection gate

- Initial connection: wait for a usable provider node, then run HTTPS GET and POST probes.
- Network handover: after rebinding TUN, wait for providers and repeat both probes before
  reporting `CONNECTED`.
- Both probes use `Proxy.Type.HTTP` at `127.0.0.1:7892`; there is no DIRECT fallback.
- GET accepts HTTP 200/204; POST accepts HTTP 200 only.
- Requests use fixed, non-sensitive payload text, bounded connect/read timeouts, disabled
  redirects and disabled caches.
- A failed probe leaves the service in recovery or fails startup; it is not reported as
  a verified connection.

## Dart security diagnostic

`MihomoSecurityAudit` provides proxy-pinned checks for:

- Public IPv4 egress address.
- Optional public IPv6 egress address (lack of IPv6 is not automatically a leak).
- HTTPS/TLS reachability.
- DNS-over-HTTPS query to Cloudflare's JSON endpoint, sent through the Mihomo proxy.
- Rejection of private, loopback, link-local, multicast, documentation and reserved IPs.

The diagnostic does **not** claim to prove system-wide DNS leak freedom, inspect other
applications' traffic, or prove that Android's lockdown policy is enabled. A full leak
audit requires a controlled authoritative DNS endpoint, packet capture or a dedicated
external test environment, plus device-level testing.

## Tests added

- Dart IP classification tests for public and non-public IPv4/IPv6 ranges.
- Kotlin response policy tests requiring successful download and upload independently.

## Validation limits

The project container used for this change does not provide Flutter/Dart or a configured
Android SDK/Gradle toolchain. Flutter analysis/tests, Kotlin compilation, APK assembly,
real DNS leak tests, IPv4/IPv6 packet capture and physical-device handover tests have not
been run. The source must not be treated as a verified release until those checks pass.
