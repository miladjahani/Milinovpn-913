# Step 17 CI repair report — v2.13.2

Target branch: `fix/step17-ci-repair`

## Scope and environment

Reproduced locally with Flutter 3.47.7 / Dart 3.13.5, Java 21, Gradle 9.3.1,
Android Gradle Plugin 9.1.0, Kotlin 2.4.0, Android SDK 36 and NDK 28.2.
The GitHub Actions run log itself was not available in this environment, so the
failed steps were reproduced from the checked-in workflows and source.

## Findings and repairs

1. **Dart analyzer (123 issues).** The reported count matched a local
   `flutter analyze`: 3 test syntax errors cascaded into many parser errors,
   plus undefined imports, a stray identifier, invalid const use and nullable
   access. All analyzer findings are now fixed without analyzer ignores or
   disabling lints.
2. **`test/mihomo_profile_test.dart`.** The closing brace for `main()` was
   placed before the remaining tests. It was moved to the end of the file. The
   secret assertion now matches the valid quoted YAML emitted by
   `MihomoConfigBuilder` (`secret: "…"`).
3. **`test/mihomo_self_heal_test.dart`.** The test imported `mihomo_profile.dart`
   but used `MihomoGroupInfo` / `MihomoNodeInfo` from `mihomo_controller.dart`;
   the import was corrected, and the policy itself now imports the controller
   that defines those types.
4. **Other compile defects.** `active_proxy_port_test.dart` now imports
   `vpn_channel.dart` for `VpnStatus`; `mili_live_scanner.dart` no longer refers
   to the undefined `entry` identifier.
5. **Dead-code warnings.** Unreferenced private widgets, fields, locals and
   imports were removed. No reachable UI or public API was removed. Deprecated
   APIs were migrated (`onReorderItem`, `scrollCacheExtent`).
6. **Stale Mihomo test.** `mihomo_routes_test.dart` expected the global group to
   contain `DIRECT` unless locked, contradicting the builder’s provider-only
   fail-closed behavior and the separate regression test. The test now asserts
   that the global group never falls back to `DIRECT`; the test was not removed
   or weakened.
7. **Tor bridge test asset.** CI only checked that the placeholder
   `assets/tor/bridges.json` existed, while `tor_bridges_test.dart` requires
   valid bridges. CI now runs `scripts/fetch_tor_bridges.sh` before the tests,
   so the existing validation runs against real bridge lines without committing
   them to the repository.
8. **Gradle HTTP 429.** `android/gradle.properties` raises Gradle’s repository
   retry count from the default 3 to 8 with a 1 s doubling backoff. Gradle
   already classifies HTTP 429 as transient, so Maven Central rate limiting no
   longer fails the build on the first answer.
9. **Kotlin / Android Gradle configuration.** The existing Gradle 9.3.1,
   AGP 9.1.0 and Kotlin 2.4.0 configuration was compiled and tested without
   changes beyond the retry hardening. Only deprecation warnings from the
   Flutter plugins and AGP’s built-in Kotlin migration were observed.

## Verification status

| Check | Status | Result |
| --- | --- | --- |
| `flutter analyze --no-pub` | **PASS** | No issues found |
| `flutter test --no-pub --concurrency=1 --timeout 120s` | **PASS** | 307 passed, 3 documented skips |
| Worker syntax and protocol tests | **PASS** | `node --check` passed; 14 protocol checks passed |
| Go tests (`scanner`, `networking`, `xray`, `psiphon`) | **PASS** | All test packages passed; psiphon has no test files |
| Android release contract / VPN lifecycle / native resource audits | **PASS** | All three Python audits passed |
| `bash -n scripts/prepare_android_gradle.sh` | **PASS** | Shell syntax passed |
| `./gradlew :app:testDebugUnitTest` | **PASS** | Android Kotlin/JVM unit tests passed |
| `flutter build apk --release` | **PASS** | 131.8 MB APK built with an ephemeral local test keystore |
| `flutter build linux --release` | **PASS** | Linux desktop bundle built |
| `flutter build windows --release` | **BLOCKED** | Command reports Windows builds require a Windows host |
| GitHub Actions remote re-run | **BLOCKED** | No access to the remote Actions run from this environment |

The three Flutter test skips are the two Xray integration tests that require
`MILICONFIG_TEST_XRAY` and the existing domain-fronting proxy-mode skip.

## Residual risks

- CI now fetches Tor bridges from the Tor Project’s Moat endpoint; a network
  outage or endpoint change can fail that step. This is the same dependency the
  release workflow already has.
- The Gradle retry properties are Gradle-internal settings. They are verified
  against Gradle 9.3.1 but should be reviewed when upgrading Gradle.
- Production release signing was not verified because the repository secrets
  are unavailable. The local release build used an explicitly temporary test
  keystore that was removed afterwards.
- Windows packaging and native Windows runtime behavior remain unverified.
- Browser QA is not applicable: this is a native Flutter application with no
  web target, and the changes do not add or alter a user-facing UI flow.
