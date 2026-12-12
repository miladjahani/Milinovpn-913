/// The installed version on desktop builds, where the Android channel that reports
/// pubspec.yaml's version isn't available. The release workflow fails if it drifts from
/// pubspec.yaml (see .github/workflows/release.yml).
const String kAppVersion = '2.13.6';
