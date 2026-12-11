# Step 13 — Release Readiness and Android Build Gate

## Scope

This step hardens the release pipeline and adds static checks for the Android security contract. It does not certify the app as production-ready without a successful Flutter/Android build and device validation.

## Changes

- Added `scripts/prepare_android_gradle.sh`. The repository carries a pinned Gradle distribution URL but the source archive does not contain generated wrapper binaries. CI now installs the pinned Gradle distribution and generates the official wrapper after Flutter has created `android/local.properties`.
- Added `:app:testDebugUnitTest` to the Android release pipeline, after Xray AAR generation and Flutter dependency resolution. The new Kotlin traffic-verification policy tests are now a release gate rather than unexecuted source-only tests.
- Updated `.gitignore` to allow Gradle wrapper scripts and JAR to be committed if/when generated in a normal development checkout.
- Added `scripts/check_android_release_contract.py` to verify private VPN service declarations, FileProvider exposure, loopback-only cleartext configuration, pinned Gradle distribution and release workflow gates.

## Static security contract

- Both Android VPN services must be `exported=false`, require `BIND_VPN_SERVICE`, and declare the VpnService intent action.
- FileProvider must remain non-exported and URI-grant-only.
- Cleartext networking must remain limited to `127.0.0.1` for the local browser-dialer endpoint.
- Release signing must use configured persistent keystore secrets; debug signing is not an implicit release fallback.

## Validation performed for this step

See `STEP13-TEST-REPORT.md` for exact command results from the current environment. Static checks do not replace Gradle compilation, Flutter tests, APK inspection or physical-device tests.

## Remaining release blockers

- The current execution environment has no Flutter/Dart SDK, Android SDK/NDK, Gradle executable, Gradle wrapper JAR/scripts, or network/DNS access to download them. Therefore Flutter analysis/tests, Android Gradle/Kotlin unit tests, APK/AAB builds and device tests cannot be run here.
- The release workflow change is source-reviewed but has not been executed on GitHub Actions. Its generated-wrapper bootstrap must be confirmed on a runner.
- Android 13–16 notification/foreground-service behavior, VPN revocation, process death, Wi-Fi/mobile handover, IPv4/IPv6 routing and DNS behavior still require physical-device or emulator validation.
- The DoH audit added in step 12 is a proxy-routed DoH reachability check; it is not proof that every app's DNS is leak-free.

## Release decision

**Not certified for production release yet.** The pipeline now contains stronger Android native test and static security gates, but no signed APK should be published until the hosted release workflow passes and real-device validation is completed.
