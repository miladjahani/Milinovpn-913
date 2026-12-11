import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Windows-only whole-system tunnel: the TUN inbound and the checks that prove the
/// machine is really inside it.
///
/// Xray's Windows TUN creates a `wintun.dll` adapter, moves the default routes into it
/// and installs WFP filters that keep traffic from slipping around the interface. The
/// proxy port opening only says the core loaded a config; it does not say the adapter
/// exists or that the default route moved, so [WindowsProbe.verify] checks both after
/// every start and the caller falls back to the system proxy when they are missing.
class WindowsTunnel {
  const WindowsTunnel._();

  static const label = 'whole-system tunnel';

  /// The adapter's name. Frozen: Windows reuses the adapter with this name on a reconnect,
  /// which keeps the start quick and the routes stable.
  static const adapterName = 'MiliConfig';

  /// The TUN addresses, in a range that does not collide with home routers.
  static const gateway = '172.19.0.1/30';

  /// The resolver the adapter hands Windows; inside [gateway], so queries enter the tunnel.
  static const dns = '172.19.0.2';

  static const mtu = 1500;

  static bool get isWindows => Platform.isWindows;

  /// The TUN inbound for this machine: every address family is routed into the adapter,
  /// the core's own connections are bound to the physical interface (otherwise the
  /// connection to the server would be routed back into the tunnel and loop) and WFP
  /// blocks DNS and misconfigured traffic that would otherwise leave around it.
  static Map<String, dynamic> inbound({
    Map<String, dynamic> sniffing = const <String, dynamic>{},
  }) => <String, dynamic>{
    'tag': 'tun',
    'protocol': 'tun',
    'settings': <String, dynamic>{
      'name': adapterName,
      'desc': 'MiliConfig',
      'mtu': mtu,
      'gateway': <String>[gateway],
      'dns': <String>[dns],
      'autoSystemRoutingTable': <String>['0.0.0.0/0', '::/0'],
      'autoOutboundsInterface': 'auto',
      'autoSystemWfpBlockLeak': <String>['dns', 'misconfigtun'],
    },
    if (sniffing.isNotEmpty) 'sniffing': sniffing,
  };

  /// The driver the adapter needs, next to the core the installer placed. A missing
  /// `wintun.dll` makes the core fail with an opaque error, so it is reported as such.
  static String? wintunBeside(String core) {
    final path =
        '${File(core).parent.path}${Platform.pathSeparator}wintun.dll';
    return File(path).existsSync() ? path : null;
  }

  /// The core's own version, for the tunnel checks page; null when it cannot be read.
  static Future<String?> coreVersion(String core) async {
    try {
      final result = await Process.run(
        core,
        const <String>['version'],
      ).timeout(const Duration(seconds: 6));
      final first = '${result.stdout}'
          .split('\n')
          .map((line) => line.trim())
          .firstWhere((line) => line.isNotEmpty, orElse: () => '');
      return first.isEmpty ? null : first;
    } on TimeoutException {
      return null;
    } catch (_) {
      return null;
    }
  }
}


/// What Windows reported about the adapter and its default routes.
///
/// [checked] is false when PowerShell could not answer (no PowerShell, a policy, a
/// timeout). In that case the tunnel is accepted as before instead of turning every
/// working machine into a proxy-only one, and the page says the check was skipped.
class WindowsTunnelState {
  final bool checked;
  final bool adapterPresent;
  final bool adapterUp;
  final bool routeV4;
  final bool routeV6;
  final int? build;

  const WindowsTunnelState({
    required this.checked,
    required this.adapterPresent,
    required this.adapterUp,
    required this.routeV4,
    required this.routeV6,
    this.build,
  });

  const WindowsTunnelState.unknown()
    : checked = false,
      adapterPresent = false,
      adapterUp = false,
      routeV4 = false,
      routeV6 = false,
      build = null;

  bool get isWindows11 => (build ?? 0) >= 22000;

  /// Whole-system capture needs a live adapter and an IPv4 default route inside it.
  /// IPv6 is reported, not required: a machine with IPv6 turned off has no `::/0` route
  /// and is still fully tunneled for the addresses it can use.
  bool get passed => !checked || (adapterUp && routeV4);

  /// Why the capture is not whole-system, in the words the card shows.
  String? get reason {
    if (passed) return null;
    if (!adapterPresent) {
      return 'Windows did not create the MiliConfig adapter';
    }
    if (!adapterUp) {
      return 'the MiliConfig adapter is not connected';
    }
    return 'the default route still leaves through the physical adapter';
  }

  String get summary {
    if (!checked) return 'Adapter check skipped (PowerShell did not answer)';
    if (!adapterPresent) return 'Adapter not created';
    if (!adapterUp) return 'Adapter not connected';
    if (!routeV4) return 'Default route is not inside the tunnel';
    return routeV6 ? 'Adapter up · IPv4 + IPv6 routed' : 'Adapter up · IPv4 routed';
  }
}

/// Reads the adapter and route state from Windows after the core starts.
class WindowsProbe {
  const WindowsProbe._();

  /// The adapter name is a constant in the app, so interpolating it into the
  /// script cannot carry a quote.
  static String _script(String adapter) => '''
\$ErrorActionPreference = 'SilentlyContinue'
\$adapter = Get-NetAdapter -Name '$adapter'
if (\$adapter) { Write-Output ("ADAPTER=" + \$adapter.Status) } else { Write-Output "ADAPTER=none" }
\$v4 = Get-NetRoute -DestinationPrefix '0.0.0.0/0' | Where-Object { \$_.ifAlias -eq '$adapter' }
if (\$v4) { Write-Output "ROUTE4=yes" } else { Write-Output "ROUTE4=no" }
\$v6 = Get-NetRoute -DestinationPrefix '::/0' | Where-Object { \$_.ifAlias -eq '$adapter' }
if (\$v6) { Write-Output "ROUTE6=yes" } else { Write-Output "ROUTE6=no" }
Write-Output ("BUILD=" + [Environment]::OSVersion.Version.Build)
''';

  /// Asks Windows about [adapter] (Xray's `MiliConfig` by default, `MiliMihomo`
  /// for the Mihomo engine). Never throws: an unanswered check is [unknown].
  static Future<WindowsTunnelState> verify({
    String adapter = WindowsTunnel.adapterName,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    if (!WindowsTunnel.isWindows) return const WindowsTunnelState.unknown();
    try {
      final result = await Process.run('powershell', <String>[
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        _script(adapter),
      ]).timeout(timeout);
      if (result.exitCode != 0) return const WindowsTunnelState.unknown();
      return parseReport('${result.stdout}');
    } on TimeoutException {
      return const WindowsTunnelState.unknown();
    } catch (_) {
      return const WindowsTunnelState.unknown();
    }
  }

  /// Parses the probe's output, so the decision is tested without Windows.
  static WindowsTunnelState parseReport(String output) {
    String? value(String key) {
      for (final line in const LineSplitter().convert(output)) {
        final trimmed = line.trim();
        if (trimmed.startsWith('$key=')) {
          return trimmed.substring(key.length + 1).trim();
        }
      }
      return null;
    }

    final adapter = (value('ADAPTER') ?? '').toLowerCase();
    if (adapter.isEmpty) return const WindowsTunnelState.unknown();
    final present = adapter != 'none';
    return WindowsTunnelState(
      checked: true,
      adapterPresent: present,
      adapterUp: present && adapter == 'up',
      routeV4: (value('ROUTE4') ?? 'no').toLowerCase() == 'yes',
      routeV6: (value('ROUTE6') ?? 'no').toLowerCase() == 'yes',
      build: int.tryParse(value('BUILD') ?? ''),
    );
  }
}
