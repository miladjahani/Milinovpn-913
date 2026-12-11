# Step 13 change log

- Added a CI-safe Gradle wrapper bootstrap script for the pinned Gradle 9.3.1 distribution.
- Added the wrapper bootstrap to the Android release workflow after Flutter resolves the SDK path.
- Added Android `:app:testDebugUnitTest` as a release gate after native Xray AAR generation.
- Added Android static release-contract checks to CI.
- Strengthened `.gitignore` exceptions so generated Gradle wrapper scripts/JAR can be committed in a normal checkout.
- Added `STEP13-RELEASE-READINESS.md` and `STEP13-TEST-REPORT.md` with scope, exact validation results and remaining blockers.

No app version bump is made in this maintenance step. No production-readiness claim is made until hosted CI and physical-device tests pass.
