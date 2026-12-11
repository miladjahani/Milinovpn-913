# Step 16 changelog

- Hardened Xray and Mihomo Android service start/stop command handling.
- Removed state-based early returns from stop dispatch to close the rapid
  connect-then-disconnect race.
- Added shared lifecycle policy and Kotlin unit tests.
- Made repeated starts idempotent while a session is transitioning or active.
- Added command-generation checks so stale queued START/STOP work cannot
  override a newer command.
- Improved VPN permission-revocation cancellation and serialized teardown.
- Added lifecycle regression assertions to the existing static audit.
- No app version bump; runtime behavior changes are limited to Android service
  lifecycle command handling.
