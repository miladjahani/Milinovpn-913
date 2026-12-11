import 'dart:async';
import 'dart:io';

import '../services/local_proxy.dart';
import '../services/my_ip.dart';

/// What a desktop build measures for itself: the delay through the tunnel, whether
/// traffic really leaves the machine, and the machine's throughput.
///
/// Android reads these from its VPN service ([VpnChannel]); a desktop build has none, so
/// without this every delay showed `-1 ms`, the speed card sat at `0 B/s` — and, worse,
/// nothing ever proved that the tunnel carried a packet, which let the dashboard say
/// "connected" over a dead core. Every number here comes from a real request or the
/// operating system's own counters.
class DesktopNet {
  const DesktopNet._();

  /// Tiny answers that prove DNS, TCP and TLS through the tunnel all work.
  static const probeUrls = <String>[
    'https://cp.cloudflare.com/generate_204',
    'https://www.gstatic.com/generate_204',
  ];

  /// True while something accepts connections on `127.0.0.1:[port]`.
  static Future<bool> listening(
    int port, {
    Duration timeout = const Duration(milliseconds: 450),
  }) async {
    Socket? socket;
    try {
      socket = await Socket.connect('127.0.0.1', port, timeout: timeout);
      return true;
    } catch (_) {
      return false;
    } finally {
      socket?.destroy();
    }
  }

  /// Milliseconds for a full TLS request through the mixed inbound — the tunnel's real
  /// delay — or null when nothing comes back through it.
  static Future<int?> delay({
    int port = LocalProxy.port,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    for (final url in probeUrls) {
      final client = HttpClient()..connectionTimeout = timeout;
      LocalProxy.apply(client, port: port);
      final watch = Stopwatch()..start();
      try {
        final request = await client.getUrl(Uri.parse(url)).timeout(timeout);
        final response = await request.close().timeout(timeout);
        await response.drain<void>().timeout(timeout);
        watch.stop();
        if (response.statusCode == 200 || response.statusCode == 204) {
          return watch.elapsedMilliseconds.clamp(1, 9999);
        }
      } catch (_) {
        // The next probe may still answer.
      } finally {
        client.close(force: true);
      }
    }
    return null;
  }

  /// The exit address the internet sees through [port]; null when the tunnel carries
  /// nothing. This is what decides "connected" on desktop.
  static Future<String?> exitIp({
    int port = LocalProxy.port,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final client = proxiedClient(port, connectTimeout: timeout);
    try {
      return await fetchExitIp(client: client, timeout: timeout);
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  /// Proves the tunnel end to end: the proxy port answers, an HTTPS request through it
  /// completes, and the exit is not this machine's own address.
  static Future<({bool ok, String? exitIp, String? reason})> verify({
    int port = LocalProxy.port,
    String? directIp,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    if (!await listening(port)) {
      return (
        ok: false,
        exitIp: null,
        reason: 'nothing is listening on 127.0.0.1:$port',
      );
    }
    final ip = await exitIp(port: port, timeout: timeout);
    if (ip == null) {
      return (
        ok: false,
        exitIp: null,
        reason: 'no HTTPS request through 127.0.0.1:$port completed',
      );
    }
    if (directIp != null && ip == directIp) {
      return (
        ok: false,
        exitIp: ip,
        reason: "traffic still left with this machine's own address ($ip)",
      );
    }
    return (ok: true, exitIp: ip, reason: null);
  }

  /// Bytes per second and the totals since [resetTraffic], from the machine's physical
  /// interfaces (loopback and the tunnel's own adapter are left out, so a packet is
  /// counted once whether it is captured by the TUN or by the system proxy).
  static Future<({int up, int down, int totalUp, int totalDown})> traffic() async {
    final counters = await _counters();
    final now = DateTime.now();
    final last = _last;
    final lastAt = _lastAt;
    _last = counters;
    _lastAt = now;
    if (counters == null) {
      return (up: 0, down: 0, totalUp: _sessionUp, totalDown: _sessionDown);
    }
    if (_base == null) _base = counters;
    final base = _base!;
    var down = 0;
    var up = 0;
    if (last != null && lastAt != null) {
      final seconds = now.difference(lastAt).inMilliseconds / 1000;
      if (seconds > 0.2) {
        final rx = counters.rx - last.rx;
        final tx = counters.tx - last.tx;
        if (rx >= 0) down = (rx / seconds).round();
        if (tx >= 0) up = (tx / seconds).round();
      }
    }
    _sessionDown = (counters.rx - base.rx).clamp(0, 1 << 62);
    _sessionUp = (counters.tx - base.tx).clamp(0, 1 << 62);
    return (
      up: up,
      down: down,
      totalUp: _sessionUp,
      totalDown: _sessionDown,
    );
  }

  /// Takes the counters as the start of a new session (called on connect and stop).
  static Future<void> resetTraffic() async {
    _last = null;
    _lastAt = null;
    _sessionUp = 0;
    _sessionDown = 0;
    _base = await _counters();
  }

  static _Counters? _last;
  static DateTime? _lastAt;
  static _Counters? _base;
  static int _sessionUp = 0;
  static int _sessionDown = 0;

  /// The physical interfaces' byte counters, or null where they cannot be read.
  static Future<_Counters?> _counters() async {
    try {
      if (Platform.isWindows) return await _windowsCounters();
      if (Platform.isLinux) return await _linuxCounters();
    } catch (_) {
      // A machine without the tool or the file: the card shows no rate.
    }
    return null;
  }

  static const _windowsScript = r'''
$rx = 0; $tx = 0
Get-NetAdapterStatistics -ErrorAction SilentlyContinue |
  Where-Object { $_.Name -notmatch 'Loopback|MiliConfig|MiliMihomo' } |
  ForEach-Object { $rx += $_.ReceivedBytes; $tx += $_.SentBytes }
Write-Output "$rx $tx"
''';

  static Future<_Counters?> _windowsCounters() async {
    final result = await Process.run('powershell', <String>[
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      _windowsScript,
    ]).timeout(const Duration(seconds: 8));
    if (result.exitCode != 0) return null;
    final parts = '${result.stdout}'.trim().split(RegExp(r'\s+'));
    if (parts.length < 2) return null;
    final rx = int.tryParse(parts[0]);
    final tx = int.tryParse(parts[1]);
    if (rx == null || tx == null) return null;
    return _Counters(rx, tx);
  }

  /// Combines every interface in `/proc/net/dev` but loopback and the tunnel's own.
  static Future<_Counters?> _linuxCounters() async {
    final file = File('/proc/net/dev');
    if (!file.existsSync()) return null;
    var rx = 0;
    var tx = 0;
    for (final line in file.readAsLinesSync()) {
      final colon = line.indexOf(':');
      if (colon <= 0) continue;
      final name = line.substring(0, colon).trim();
      if (name == 'lo' ||
          name.startsWith('tun') ||
          name.startsWith('miliconfig')) {
        continue;
      }
      final fields = line.substring(colon + 1).trim().split(RegExp(r'\s+'));
      if (fields.length < 9) continue;
      rx += int.tryParse(fields[0]) ?? 0;
      tx += int.tryParse(fields[8]) ?? 0;
    }
    return _Counters(rx, tx);
  }
}

class _Counters {
  final int rx;
  final int tx;
  const _Counters(this.rx, this.tx);
}
