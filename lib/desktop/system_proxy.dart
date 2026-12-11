import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// Points the desktop's own traffic settings at the local tunnel and puts them back on
/// disconnect. Windows uses the WinINET proxy (HKCU), Linux the GNOME/GTK proxy settings; both
/// are restored to what the user had before.
class SystemProxy {
  static const _kLinuxMode = 'desktop.proxy.previousMode';
  static const _kWindowsProxy = 'desktop.proxy.previousServer';
  static const _kWindowsEnabled = 'desktop.proxy.previousEnabled';

  /// Restore a proxy left behind by a crashed previous process.
  static Future<void> recoverStale() async {
    if (!Platform.isWindows) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!prefs.containsKey(_kWindowsEnabled)) return;
      final current = await _winSettings();
      if (current.server.contains('127.0.0.1:')) await disable();
    } catch (_) {
      // Startup must remain available if registry access is restricted.
    }
  }

  /// Routes traffic through the tunnel; returns a short note for the UI (or why it could not).
  static Future<String> enable(int port) async {
    if (Platform.isWindows) return _enableWindows(port);
    if (Platform.isMacOS) return 'The tunnel is on 127.0.0.1:$port (set it in Network settings).';
    return _enableLinux(port);
  }

  /// Puts the previous settings back; safe to call when nothing was changed.
  static Future<void> disable() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (Platform.isWindows) {
        if (!prefs.containsKey(_kWindowsEnabled)) return;
        final wasEnabled = prefs.getBool(_kWindowsEnabled) ?? false;
        final server = prefs.getString(_kWindowsProxy) ?? '';
        await _regSet('ProxyEnable', 'REG_DWORD', wasEnabled ? '1' : '0');
        if (server.isNotEmpty) {
          await _regSet('ProxyServer', 'REG_SZ', server);
        } else {
          await _regDelete('ProxyServer');
        }
        await prefs.remove(_kWindowsEnabled);
        await prefs.remove(_kWindowsProxy);
        await _notifyWindows();
        return;
      }
      final mode = prefs.getString(_kLinuxMode);
      if (mode == null) return;
      await _gsettings(['set', 'org.gnome.system.proxy', 'mode', mode]);
      await prefs.remove(_kLinuxMode);
    } catch (_) {
      // No settings backend (headless session, missing gsettings): nothing to restore.
    }
  }

  static const _winKey =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';

  static Future<String> _enableWindows(int port) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Remember the user's own settings once, so disconnecting restores them. A fresh
      // profile has neither value, and `reg query /v` fails on a missing one — which used to
      // abort the whole switch and leave the tunnel running behind an unchanged proxy — so
      // read the key as a whole instead.
      if (!prefs.containsKey(_kWindowsEnabled)) {
        final current = await _winSettings();
        await prefs.setBool(_kWindowsEnabled, current.enable);
        await prefs.setString(_kWindowsProxy, current.server);
      }
      await _regSet(
        'ProxyServer',
        'REG_SZ',
        'http=127.0.0.1:$port;https=127.0.0.1:$port;socks=127.0.0.1:$port',
      );
      await _regSet('ProxyEnable', 'REG_DWORD', '1');
      await _notifyWindows();
      return 'System proxy on 127.0.0.1:$port';
    } catch (e) {
      return 'Tunnel is on 127.0.0.1:$port. Windows proxy was not changed: $e';
    }
  }

  /// The current WinINET proxy values; values that are not set read as off and empty.
  static Future<({bool enable, String server})> _winSettings() async {
    final out = await _reg(['query', _winKey]);
    var enable = false;
    var server = '';
    for (final line in out.split('\n')) {
      final parts = line.trim().split(RegExp(r'\s{2,}'));
      if (parts.length < 3) continue;
      final value = parts.last.trim();
      switch (parts.first.trim()) {
        case 'ProxyEnable':
          enable = value.endsWith('1');
        case 'ProxyServer':
          server = value;
      }
    }
    return (enable: enable, server: server);
  }

  static Future<void> _regSet(String name, String type, String value) =>
      _reg(['add', _winKey, '/v', name, '/t', type, '/d', value, '/f']);

  /// Removing a value that is not there is not an error worth reporting.
  static Future<void> _regDelete(String name) async {
    try {
      await _reg(['delete', _winKey, '/v', name, '/f']);
    } catch (_) {
      // Already absent.
    }
  }

  static Future<void> _notifyWindows() async {
    if (!Platform.isWindows) return;
    const script = r'''Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class MiliWinInet {
  [DllImport("wininet.dll", SetLastError=true)] public static extern bool InternetSetOption(IntPtr h, int option, IntPtr buffer, int length);
}
'@;
[MiliWinInet]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0) | Out-Null;
[MiliWinInet]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0) | Out-Null''';
    try {
      final result = await Process.run('powershell', ['-NoProfile', '-NonInteractive', '-Command', script]);
      if (result.exitCode != 0) throw StateError('${result.stderr}'.trim());
    } catch (_) {
      // Registry state is already applied; notification is best-effort on locked systems.
    }
  }

  static Future<String> _enableLinux(int port) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!prefs.containsKey(_kLinuxMode)) {
        final mode = await _gsettings([
          'get',
          'org.gnome.system.proxy',
          'mode',
        ]);
        await prefs.setString(
          _kLinuxMode,
          _unquote(mode).replaceAll("'", ''),
        );
      }
      await _gsettings(['set', 'org.gnome.system.proxy', 'mode', 'manual']);
      for (final scheme in ['http', 'https', 'socks']) {
        await _gsettings([
          'set',
          'org.gnome.system.proxy.$scheme',
          'host',
          '127.0.0.1',
        ]);
        await _gsettings([
          'set',
          'org.gnome.system.proxy.$scheme',
          'port',
          '$port',
        ]);
      }
      return 'System proxy on 127.0.0.1:$port';
    } catch (e) {
      return 'Tunnel is on 127.0.0.1:$port. Desktop proxy was not changed: $e';
    }
  }

  static Future<String> _gsettings(List<String> args) async {
    final result = await Process.run('gsettings', args);
    if (result.exitCode != 0) {
      throw StateError('${result.stderr}'.trim());
    }
    return '${result.stdout}'.trim();
  }

  static Future<String> _reg(List<String> args) async {
    final result = await Process.run('reg', args, runInShell: true);
    if (result.exitCode != 0) {
      throw StateError('${result.stderr}'.trim());
    }
    return '${result.stdout}';
  }

  static String _unquote(String value) {
    final trimmed = value.trim();
    if (trimmed.length >= 2 &&
        (trimmed.startsWith("'") || trimmed.startsWith('"'))) {
      return trimmed.substring(1, trimmed.length - 1);
    }
    return trimmed;
  }
}
