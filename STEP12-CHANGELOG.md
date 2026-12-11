# Step 12 change log

- Native Mihomo startup now waits for provider readiness and real HTTPS GET + POST
  success through the loopback mixed proxy before publishing CONNECTED.
- Native network handover recovery repeats the same checks after TUN rebind; a TUN
  descriptor alone no longer qualifies as a recovered connection.
- Probe requests use an explicit HTTP proxy at 127.0.0.1:7892, fixed non-sensitive
  upload content, bounded timeouts, disabled redirects and no DIRECT fallback.
- Added `TrafficVerificationPolicy` and Kotlin unit tests for strict GET/POST response
  acceptance.
- Added `MihomoSecurityAudit` for proxy-pinned public IPv4/IPv6 egress and DoH checks,
  plus IP range validation tests.
- Added `STEP12-SECURITY-END-TO-END-AUDIT.md` documenting scope and limits.
