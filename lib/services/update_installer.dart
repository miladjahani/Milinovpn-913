import 'dart:io';
import 'package:crypto/crypto.dart';

import 'package:http/http.dart' as http;

import 'updates.dart';
import 'vpn_channel.dart';

/// Downloads the release APK to the app cache. The actual install is handled by Android's
/// package installer (see VpnChannel.installApk); nothing here needs a third-party plugin.
class UpdateInstaller {
  final http.Client client;

  /// A test seam; production uses the app's native cache directory.
  final Future<String> Function()? cacheDir;
  const UpdateInstaller(this.client, {this.cacheDir});

  /// Downloads [update]'s APK and reports progress as a fraction (0–1). Returns the file.
  Future<File> download(
    AppUpdate update, {
    void Function(double fraction, int received, int total)? onProgress,
  }) async {
    final url = update.apkUrl;
    if (url == null || url.isEmpty) {
      throw const UpdateException(
        'This release has no APK for this phone. Open the release page instead.',
      );
    }

    final base = await (cacheDir?.call() ?? VpnChannel.cacheDir());
    if (base.isEmpty) {
      throw const UpdateException("Couldn't find the app cache directory.");
    }
    final dir = Directory('$base/updates');
    await dir.create(recursive: true);
    await _removeStalePartialFiles(dir);
    final file = File('${dir.path}/MiliConfig-${update.version}.apk');
    // Never stream directly into the installable path: an interrupted download must
    // not destroy a previously verified APK or leave a corrupt file looking complete.
    final partial = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.part');
    var committed = false;

    try {
      final request = http.Request('GET', Uri.parse(url));
      final http.StreamedResponse response;
      try {
        response = await client.send(request).timeout(const Duration(seconds: 30));
      } catch (e) {
        throw UpdateException("Can't reach GitHub: $e");
      }
      if (response.statusCode != 200) {
        await response.stream.drain<void>();
        throw UpdateException('Download failed (HTTP ${response.statusCode})');
      }

      final total = response.contentLength ?? 0;
      var received = 0;
      final sink = partial.openWrite();
      try {
        await for (final chunk in response.stream) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(
            total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : 0.0,
            received,
            total,
          );
        }
      } catch (e) {
        throw UpdateException('The download was interrupted: $e');
      } finally {
        await sink.close();
      }

      if (received < 64 * 1024) {
        throw const UpdateException('The downloaded file is incomplete. Try again.');
      }
      if (update.checksumUrl != null && update.checksumAssetName != null) {
        await _verifyChecksum(partial, update.checksumUrl!, update.checksumAssetName!);
      }
      if (!await _isZip(partial)) {
        throw const UpdateException('GitHub returned a file that is not an APK.');
      }

      // Rename only after size, checksum (when supplied), and APK signature bytes pass.
      // On Android/Linux rename replaces the prior target atomically.
      await partial.rename(file.path);
      committed = true;
      return file;
    } finally {
      if (!committed && await partial.exists()) {
        await partial.delete();
      }
    }
  }

  /// Removes only abandoned temporary downloads. Completed APKs are never pruned here.
  Future<void> _removeStalePartialFiles(Directory directory) async {
    final cutoff = DateTime.now().subtract(const Duration(hours: 24));
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.part')) continue;
      try {
        final modified = await entity.lastModified();
        if (modified.isBefore(cutoff)) await entity.delete();
      } on FileSystemException {
        // A concurrent download may have removed the temporary file already.
      }
    }
  }

  Future<void> _verifyChecksum(File file, String checksumUrl, String assetName) async {
    final http.Response response;
    try {
      response = await client.get(Uri.parse(checksumUrl), headers: const {'User-Agent': 'MiliConfig'})
          .timeout(const Duration(seconds: 20));
    } catch (e) {
      await file.delete();
      throw UpdateException('Could not verify the release checksum: $e');
    }
    if (response.statusCode != 200) {
      await file.delete();
      throw UpdateException('Checksum download failed (HTTP ${response.statusCode}).');
    }
    final line = response.body.split(RegExp(r'\r?\n')).where((row) => row.trim().endsWith(assetName)).firstOrNull;
    final expected = line == null ? null : line.trim().split(RegExp(r'\s+')).first.toLowerCase();
    if (expected == null || !RegExp(r'^[a-f0-9]{64}$').hasMatch(expected)) {
      await file.delete();
      throw const UpdateException('The release checksum does not contain this APK.');
    }
    final actual = (await sha256.bind(file.openRead()).first).toString();
    if (actual != expected) {
      await file.delete();
      throw const UpdateException('APK SHA-256 verification failed. The file was discarded.');
    }
  }

  static Future<bool> _isZip(File file) async {
    final handle = await file.open();
    try {
      final head = await handle.read(2);
      return head.length == 2 && head[0] == 0x50 && head[1] == 0x4B;
    } finally {
      await handle.close();
    }
  }
}
