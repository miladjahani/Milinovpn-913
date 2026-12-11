import 'package:flutter/foundation.dart';

/// The architecture of a Linux desktop build, set by the release workflow:
/// `flutter build linux --dart-define=DESKTOP_ARCH=arm64`. Desktop builds are x64 by default.
const String desktopArch = String.fromEnvironment(
  'DESKTOP_ARCH',
  defaultValue: 'x64',
);

/// Tunneling (Xray, Psiphon, Tor, Mihomo) lives in the Android app's native layer, so the
/// desktop builds are the same client without a tunnel: profiles, Cloudflare deployments,
/// DNS, exit locations, config tools, file import/export and updates all work there.
bool get isAndroidPlatform =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

bool get isDesktopPlatform =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS);

/// The release asset suffix for this desktop build, matching the names
/// .github/workflows/release.yml publishes (`miliconfig-<version>-<suffix>`).
String? get desktopReleaseSuffix {
  if (!isDesktopPlatform) return null;
  return switch (defaultTargetPlatform) {
    TargetPlatform.linux => 'linux-$desktopArch.tar.gz',
    TargetPlatform.windows => 'windows-x64-setup.exe',
    _ => null,
  };
}

/// The human name of the running platform, for messages.
String get platformLabel => switch (defaultTargetPlatform) {
  TargetPlatform.android => 'Android',
  TargetPlatform.iOS => 'iOS',
  TargetPlatform.linux => 'Linux',
  TargetPlatform.windows => 'Windows',
  TargetPlatform.macOS => 'macOS',
  TargetPlatform.fuchsia => 'Fuchsia',
};
