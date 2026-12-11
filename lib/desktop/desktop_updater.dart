import 'dart:io';

import 'package:http/http.dart' as http;

import 'desktop_files.dart';

class DesktopUpdateException implements Exception {
  final String message;
  const DesktopUpdateException(this.message);

  @override
  String toString() => message;
}

/// Self-updates for the desktop builds: Android hands an APK to the package installer, but a
/// desktop build can only fetch the new file (the Windows installer or the Linux archive), so
/// it saves it into Downloads and shows it in the file manager.
class DesktopUpdater {
  final http.Client client;
  const DesktopUpdater(this.client);

  Future<File> download({
    required String url,
    required String fileName,
    void Function(double fraction)? onProgress,
  }) async {
    final dir = await DesktopFiles.downloadsDirectory();
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    final http.StreamedResponse response;
    try {
      response = await client
          .send(http.Request('GET', Uri.parse(url)))
          .timeout(const Duration(seconds: 60));
    } catch (e) {
      throw DesktopUpdateException("Can't reach GitHub: $e");
    }
    if (response.statusCode != 200) {
      throw DesktopUpdateException('GitHub answered HTTP ${response.statusCode}');
    }
    final total = response.contentLength ?? 0;
    final sink = file.openWrite();
    var received = 0;
    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress?.call(received / total);
      }
    } finally {
      await sink.close();
    }
    onProgress?.call(1);
    return file;
  }

}

/// Reveals a downloaded desktop update in the file manager.
Future<void> revealDownload(File file) => DesktopFiles.reveal(file);
