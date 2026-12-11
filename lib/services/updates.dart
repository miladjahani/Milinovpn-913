import 'dart:convert';

import 'package:http/http.dart' as http;

/// A newer release on GitHub (see [UpdateChecker]).
class AppUpdate {
  final String version;

  /// The release notes (Markdown, shown as text).
  final String notes;

  /// The release page.
  final String pageUrl;

  /// The APK for this phone's ABI, or null if the release has none (then [pageUrl]).
  final String? apkUrl;

  /// Optional GitHub SHA256SUMS asset for the selected APK.
  final String? checksumUrl;
  final String? checksumAssetName;

  /// The desktop archive for this platform (Windows/Linux), or null on Android.
  final String? desktopUrl;

  /// The desktop archive's file name (e.g. `miliconfig-2.6.0-linux-x64.tar.gz`).
  final String? desktopName;

  const AppUpdate({
    required this.version,
    required this.notes,
    required this.pageUrl,
    this.apkUrl,
    this.checksumUrl,
    this.checksumAssetName,
    this.desktopUrl,
    this.desktopName,
  });
}

class UpdateException implements Exception {
  final String message;
  const UpdateException(this.message);

  @override
  String toString() => message;
}

/// Checks the repository's latest release (drafts and pre-releases aren't "latest") against
/// the installed version. Releases are tagged vX.Y.Z and carry one APK per ABI, named
/// `miliconfig-X.Y.Z-<abi>.apk` (see .github/workflows/release.yml).
class UpdateChecker {
  static const repository = 'miladjahani/Milinovpn';
  static const _latest = 'https://api.github.com/repos/$repository/releases/latest';

  final http.Client client;
  const UpdateChecker(this.client);

  /// The newer release, or null when [installed] is the latest. [abis]: the phone's, preferred
  /// first. [desktopAssetSuffix]: set on desktop builds, matching the file published for
  /// that platform.
  Future<AppUpdate?> check({
    required String installed,
    required List<String> abis,
    String? desktopAssetSuffix,
  }) async {
    final http.Response res;
    try {
      res = await client
          .get(
            Uri.parse(_latest),
            headers: {
              'Accept': 'application/vnd.github+json',
              'User-Agent': 'MiliConfig',
            },
          )
          .timeout(const Duration(seconds: 20));
    } catch (e) {
      throw UpdateException("Can't reach GitHub: $e");
    }
    if (res.statusCode == 404) {
      throw const UpdateException(
        'GitHub returned 404. The repository may be private or have no published release; update status is unknown.',
      );
    }
    if (res.statusCode != 200) {
      throw UpdateException('GitHub answered HTTP ${res.statusCode}');
    }
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      throw const UpdateException('Unexpected answer from GitHub');
    }
    final version = '${json['tag_name'] ?? ''}'.replaceFirst(RegExp('^v'), '');
    if (compareVersions(version, installed) <= 0) return null;
    final assets = (json['assets'] as List? ?? const []).whereType<Map>();
    String? apkUrl;
    String? desktopUrl;
    String? desktopName;
    String? checksumUrl;
    String? checksumAssetName;
    if (desktopAssetSuffix != null) {
      final match = assets
          .where((a) => '${a['name']}'.endsWith('-$desktopAssetSuffix'))
          .firstOrNull;
      if (match != null) {
        desktopName = '${match['name']}';
        desktopUrl = '${match['browser_download_url']}';
      }
    } else {
      for (final abi in abis) {
        apkUrl = assets
            .where((a) => '${a['name']}'.endsWith('-$abi.apk'))
            .map((a) => '${a['browser_download_url']}')
            .firstOrNull;
        if (apkUrl != null) {
          final selected = assets.where((a) => '${a['browser_download_url']}' == apkUrl).firstOrNull;
          checksumUrl = assets.where((a) => '${a['name']}' == 'SHA256SUMS').map((a) => '${a['browser_download_url']}').firstOrNull;
          checksumAssetName = selected == null ? null : '${selected['name']}';
          break;
        }
      }
    }
    return AppUpdate(
      version: version,
      notes: '${json['body'] ?? ''}'.trim(),
      pageUrl: '${json['html_url'] ?? 'https://github.com/$repository/releases'}',
      apkUrl: apkUrl,
      checksumUrl: checksumUrl,
      checksumAssetName: checksumAssetName,
      desktopUrl: desktopUrl,
      desktopName: desktopName,
    );
  }
}

/// Compares "X.Y.Z" versions numerically (missing or non-numeric parts count as 0); anything
/// after a "+" or "-" (build number, pre-release) is ignored.
int compareVersions(String a, String b) {
  List<int> parts(String v) => v.split(RegExp(r'[+-]')).first.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  final pa = parts(a), pb = parts(b);
  for (var i = 0; i < 3; i++) {
    final x = i < pa.length ? pa[i] : 0, y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}
