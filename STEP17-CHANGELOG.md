# Step 17 changelog — native resource and update-cache hardening

- Hardened native version probes: subprocesses now have a bounded execution
  window, graceful termination, force-stop fallback, and a 64 KiB output cap.
- Activity-scoped background executors now use `shutdownNow()` during Activity
  destruction so queued work is cancelled instead of being drained after the
  Flutter host is gone.
- Made APK updates transactional: downloads go to unique `.part` files; the
  existing verified APK is preserved until the new file passes size, optional
  SHA-256, and ZIP-signature checks; incomplete temporary files are removed.
- Removed destructive recursive deletion of the entire update directory before
  a download; abandoned `.part` files older than 24 hours are pruned without
  deleting completed APKs.
- Added `scripts/audit_native_resources.py` and wired it into CI and release
  source gates.
- Added regression tests for preserving a prior APK and cleaning partial files.
- No app version bump.

## Validation boundaries

Static resource audits and Worker protocol tests can run in this environment.
Flutter/Dart and Android SDK/Gradle are unavailable here, so Flutter tests,
Android unit tests, heap profiling, process/file-descriptor measurements, and
long-duration physical-device battery/memory tests are not certified.
