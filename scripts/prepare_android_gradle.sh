#!/usr/bin/env bash
# Bootstrap the checked-in Gradle wrapper configuration when wrapper binaries are
# intentionally omitted from a source archive. CI installs Gradle first, then this
# script generates the official wrapper for the pinned distribution.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ANDROID_DIR="$ROOT/android"
WRAPPER_VERSION="9.3.1"

if ! command -v gradle >/dev/null 2>&1; then
  echo "ERROR: Gradle is not installed. Install Gradle ${WRAPPER_VERSION} or use gradle/actions/setup-gradle before running this script." >&2
  exit 1
fi

if [[ ! -f "$ANDROID_DIR/local.properties" ]]; then
  echo "ERROR: android/local.properties is missing. Run 'flutter pub get' first so Flutter can write the SDK path." >&2
  exit 1
fi

cd "$ANDROID_DIR"
gradle --no-daemon wrapper --gradle-version "$WRAPPER_VERSION" --distribution-type all

for required in gradlew gradlew.bat gradle/wrapper/gradle-wrapper.jar gradle/wrapper/gradle-wrapper.properties; do
  if [[ ! -s "$required" ]]; then
    echo "ERROR: Gradle wrapper generation did not create android/$required" >&2
    exit 1
  fi
done
chmod +x gradlew
./gradlew --version
