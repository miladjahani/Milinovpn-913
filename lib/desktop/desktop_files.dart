import 'dart:io';

import 'package:file_selector/file_selector.dart';

/// File dialogs for the desktop builds, matching what VpnChannel's Android pickers do:
/// import a config from a file, save one somewhere, or keep one in Downloads.
class DesktopFiles {
  static const _configs = XTypeGroup(
    label: 'Configs',
    extensions: ['json', 'txt', 'conf', 'yaml', 'yml', 'wg', 'ovpn', 'toml'],
  );

  /// Opens a file picker; null when the user cancels.
  static Future<({String name, String content})?> pick() async {
    final file = await openFile(acceptedTypeGroups: const [_configs]);
    if (file == null) return null;
    return (name: file.name, content: await file.readAsString());
  }

  /// Opens a save dialog; returns where the file was written, or null if cancelled.
  static Future<String?> save({
    required String name,
    required String content,
  }) async {
    final location = await getSaveLocation(suggestedName: name);
    if (location == null) return null;
    final file = File(location.path);
    await file.writeAsString(content);
    return file.path;
  }

  /// Writes [content] into the Downloads folder and reveals it, standing in for Android's
  /// share sheet. Returns the path.
  static Future<String?> share({
    required String name,
    required String content,
  }) async {
    final dir = await downloadsDirectory();
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    await file.writeAsString(content);
    await DesktopFiles.reveal(file);
    return file.path;
  }

  /// Shows [file] in the system file manager, selected where the platform supports it.
  static Future<void> reveal(File file) async {
    try {
      if (Platform.isWindows) {
        await Process.run('explorer.exe', ['/select,', file.path]);
      } else if (Platform.isMacOS) {
        await Process.run('open', ['-R', file.path]);
      } else {
        await Process.run('xdg-open', [file.parent.path]);
      }
    } catch (_) {
      // No file manager (or a headless session): the caller still gets the path.
    }
  }

  /// The user's Downloads folder, created when missing.
  static Future<Directory> downloadsDirectory() async {
    final home =
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        Directory.systemTemp.path;
    final dir = Directory('$home${Platform.pathSeparator}Downloads');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// True when files can be written to the Downloads folder.
  static Future<bool> get canSave async {
    try {
      await downloadsDirectory();
      return true;
    } catch (_) {
      return false;
    }
  }
}
