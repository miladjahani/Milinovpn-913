# Step 15 changelog

- Made Mihomo proxy-provider readiness polling cancellable.
- Wired explicit Stop requests into initial startup and network recovery waits.
- Added deterministic Kotlin tests for the provider wait deadline/cancellation policy.
- Added CI/release static regression assertions for cancellable waits.
- No app version bump; no subscription format or Worker behavior changes.
