import 'dart:async';
import 'dart:ui';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import '../platform_support.dart';

const _sizeKey = 'desktop.window.size';
const _positionKey = 'desktop.window.position';

/// The size the desktop window opens at the first time (and the minimum it can shrink to).
const defaultDesktopWindowSize = Size(1180, 820);
const minimumDesktopWindowSize = Size(760, 560);

/// Gives the desktop builds a normal desktop window: remembered size and position, a
/// minimum size and a proper title. A phone-sized window would make the dashboard unusable.
Future<void> initDesktopWindow({Future<void> Function()? beforeClose}) async {
  if (!isDesktopPlatform) return;
  await windowManager.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final size = parseWindowSize(prefs.getString(_sizeKey));
  final position = parseWindowPosition(prefs.getString(_positionKey));
  final options = WindowOptions(
    size: size ?? defaultDesktopWindowSize,
    minimumSize: minimumDesktopWindowSize,
    center: position == null,
    title: 'MiliConfig',
    titleBarStyle: TitleBarStyle.normal,
  );
  await windowManager.waitUntilReadyToShow(options, () async {
    if (position != null) await windowManager.setPosition(position);
    await windowManager.show();
    await windowManager.focus();
  });
  windowManager.addListener(_WindowStateSaver(prefs));
  if (beforeClose != null) {
    // Closing the window must stop the core and restore the system proxy.
    await windowManager.setPreventClose(true);
    windowManager.addListener(_CloseGuard(beforeClose));
  }
}

class _CloseGuard with WindowListener {
  final Future<void> Function() beforeClose;
  bool _closing = false;

  _CloseGuard(this.beforeClose);

  @override
  void onWindowClose() async {
    if (_closing) return;
    _closing = true;
    try {
      await beforeClose();
    } finally {
      await windowManager.destroy();
    }
  }
}

/// "1180x820" → Size; null when the stored value is missing or unusable.
Size? parseWindowSize(String? raw) {
  if (raw == null) return null;
  final parts = raw.split('x');
  if (parts.length != 2) return null;
  final width = double.tryParse(parts[0]);
  final height = double.tryParse(parts[1]);
  if (width == null || height == null) return null;
  if (width < minimumDesktopWindowSize.width ||
      height < minimumDesktopWindowSize.height) {
    return null;
  }
  return Size(width, height);
}

/// "120,80" → Offset; null when the stored value is missing or unusable.
Offset? parseWindowPosition(String? raw) {
  if (raw == null) return null;
  final parts = raw.split(',');
  if (parts.length != 2) return null;
  final dx = double.tryParse(parts[0]);
  final dy = double.tryParse(parts[1]);
  if (dx == null || dy == null) return null;
  return Offset(dx, dy);
}

/// Writes the window's size and position back after the user resizes or moves it, debounced
/// so a drag doesn't hit the disk on every frame.
class _WindowStateSaver with WindowListener {
  final SharedPreferences prefs;
  Timer? _timer;

  _WindowStateSaver(this.prefs);

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 600), () async {
      try {
        if (await windowManager.isMaximized() ||
            await windowManager.isFullScreen()) {
          return;
        }
        final size = await windowManager.getSize();
        final position = await windowManager.getPosition();
        await prefs.setString(_sizeKey, '${size.width}x${size.height}');
        await prefs.setString(
          _positionKey,
          '${position.dx},${position.dy}',
        );
      } catch (_) {
        // The window may already be gone while quitting; nothing to restore then.
      }
    });
  }

  @override
  void onWindowResize() => _schedule();

  @override
  void onWindowMove() => _schedule();
}
