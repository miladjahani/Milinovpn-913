# v2.13.4 release-pipeline repair

## Observed failure

The v2.13.3 tag run of the Release workflow failed at **Prepare Gradle wrapper**
(`gh run 48845872979`, 2026-12-11). The APK step never ran, and the Linux and Windows
jobs, which depend on the Android job, were skipped. The release therefore had no files.

A second, independent failure affected manual releases: `gh run 48830349735`
(workflow_dispatch from `main`) was rejected by the version check because `main` was
treated as a `release/vX.Y.Z` branch.

## Root causes

1. **Missing Android NDK.** Flutter 3.47.7 pins NDK `28.2.13676358` for the app. The
   `ubuntu-latest` runner image ships NDK 27.3, 29.0 and 30.0 only. Gradle configures
   the `:app` project while generating the wrapper, finds that the requested NDK is not
   installed, and fails before packaging. Reproduced locally by hiding the NDK:
   `NDK is not installed` from the Gradle configuration phase.
2. **Manual release rejected.** The version check assumed every branch ref was
   `release/vX.Y.Z`; a manual run from `main` compared `main` with the pubspec version
   and exited immediately.

## Changes

- The Release workflow installs `ndk;28.2.13676358` with `sdkmanager` before Gradle.
  `scripts/check_android_release_contract.py` now fails if that install disappears.
- `workflow_dispatch` from `main` is accepted and uses the `pubspec.yaml` version.
  Tag and `release/vX.Y.Z` pushes still have to match it; other branches are rejected.
- Release tags are pinned with `target_commitish: ${{ github.sha }}`, so a manual or
  branch run tags the commit it built.
- Each platform uploads its files with `actions/upload-artifact`, so APKs, the Linux
  archive and the Windows installer are downloadable from the run even if release
  publication fails later.
- Linux and Windows uploads set the same release name as the Android job, so later
  jobs cannot rename the release to the bare tag.
- Version bumped to `2.13.4+42`; `lib/version.dart` and `RELEASE_NOTES.md` are in sync.

## Verification

| Check | Status | Result |
| --- | --- | --- |
| NDK failure reproduction | PASS | Gradle fails with `NDK is not installed` when 28.2 is absent |
| NDK install step | PASS | Installs `ndk;28.2.13676358`; skips when already present; fails clearly otherwise |
| `scripts/prepare_android_gradle.sh` with 28.2 installed | PASS | Wrapper generated and `gradlew --version` reports 9.3.1 |
| Version-check matrix | PASS | tag, release branch, manual `main`, mismatches and other branches |
| `actionlint` on both workflows | PASS | No syntax or expression errors |
| `python3 scripts/check_android_release_contract.py` | PASS | All Android release gates, including the NDK install |
| VPN lifecycle / native resource audits | PASS | Both static source audits |
| Go module tests (`scanner`, `networking`, `xray`, `psiphon`) | PASS | All packages; psiphon has no test files |
| Worker minify, syntax and protocol tests | PASS | 14 protocol checks |
| `flutter analyze --no-pub` | PASS | No issues |
| `flutter test --no-pub --concurrency=1 --timeout 120s` | PASS | 307 passed, 3 documented skips |
| `./gradlew :app:testDebugUnitTest` | PASS | Android Kotlin/JVM unit tests |
| Android release APKs | PASS | Split arm64-v8a/armeabi-v7a/x86_64 and universal APKs with a temporary local test key |
| `flutter build linux --release` | PASS | Bundle built locally |
| Linux packaging | PASS | `miliconfig-2.13.4-linux-x64.tar.gz` (30 MB) with Xray and checksum |
| Windows release build | BLOCKED | Requires a Windows host; runs on `windows-latest` in CI |
| Windows packaging inputs | PASS | Xray/Mihomo archives, Tor bundle hash, and every bundled file path |
| GitHub Actions re-run | BLOCKED | Cannot trigger a workflow or push a tag from this environment |
| Production signing | BLOCKED | Repository secrets are not available here |

## Residual risks

- The run still needs the four signing secrets; without them the workflow fails at the
  signing gate instead of publishing a debug-signed APK. This is intentional.
- The first fixed run downloads the NDK (about 1 GB), so it is slower than later runs;
  the runner image does not cache it.
- Windows packaging and the Inno Setup installer can only be verified on a Windows
  runner.
