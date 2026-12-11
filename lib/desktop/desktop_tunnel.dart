import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'windows_tunnel.dart';

/// How the desktop build captures traffic.
enum TunnelMode {
  /// Nothing runs.
  off,

  /// A TUN interface takes the whole machine's traffic, including programs that ignore
  /// proxies (games, terminals, update services).
  wholeSystem,

  /// Only the mixed inbound plus the system proxy: programs that ignore the system proxy are
  /// not tunneled. Used when the TUN could not be created (no administrator/root, no
  /// `wintun.dll`).
  systemProxy,
}

/// The desktop tunnel: the same Xray config the Android app builds, run by a bundled
/// Xray-core process instead of the Android VPN service.
///
/// On Windows and Linux the core creates its own TUN interface and installs the default routes
/// itself ([DesktopTun]), so the whole system is tunneled. When that is not permitted — a Linux
/// build started without root, or a core without `wintun.dll` — the same config is started
/// again with the mixed inbound only and the caller points the system proxy at
/// `127.0.0.1:[proxyPort]`, so Connect still works instead of failing.
class DesktopTunnel {
  /// Xray's mixed inbound, shared with the Android build (see XrayConfigBuilder).
  static const proxyPort = 10808;

  /// Set by tests (and by `--dart-define=CORE_PATH=...`) to run a core from elsewhere.
  static String? corePathOverride;

  Process? _process;
  File? _configFile;
  final List<String> _log = <String>[];
  DateTime? startedAt;
  TunnelMode _mode = TunnelMode.off;
  String? _note;

  /// True while another process (the Mihomo engine) carries the tunnel, so the
  /// dashboard and the checks page describe the same capture.
  bool _external = false;

  /// Called when the core stops by itself (a crash, a lost adapter) rather than by
  /// [stop] — the app uses it to stop showing protection that is no longer there.
  void Function(String reason)? onUnexpectedExit;

  bool get isRunning => _process != null || _external;

  /// Records the capture of an engine this class does not own (Mihomo on
  /// Windows), so the UI shows one tunnel state instead of two.
  void attachExternal({required bool wholeSystem, String? note}) {
    _external = true;
    _mode = wholeSystem ? TunnelMode.wholeSystem : TunnelMode.systemProxy;
    _note = note;
  }

  /// Forgets an external capture once its engine has been stopped.
  void detachExternal() {
    if (!_external) return;
    _external = false;
    _mode = TunnelMode.off;
    _note = null;
  }

  /// The capture the running core uses; [TunnelMode.off] while nothing runs.
  TunnelMode get mode => _mode;

  /// True when the TUN interface carries the whole machine's traffic.
  bool get isWholeSystem => _mode == TunnelMode.wholeSystem;

  /// What the UI should say about the capture — including why it is not the whole system.
  String? get note => _note;

  /// The lines the core printed since the last start attempt.
  List<String> get log => List.unmodifiable(_log);

  /// Starts the core with [config] and returns the capture it settled on.
  ///
  /// [wholeSystem] asks for the TUN interface first; false goes straight to the proxy (the
  /// app's proxy mode). The TUN is tried before the proxy, so a machine where it works never
  /// pays for the fallback.
  Future<TunnelMode> start(
    Map<String, dynamic> config, {
    bool wholeSystem = true,
  }) async {
    await stop();
    _note = null;
    final core = findCore();
    if (core == null) {
      throw const DesktopTunnelException(
        'Xray core not found. Reinstall the app (the release bundles xray next to it).',
      );
    }
    await _killStaleCore();
    // A core that outlived its pid file (a crash, an older build, a second window) still
    // holds the proxy port, and the new core then exits at startup with an opaque code:
    // free the port first when the owner is provably our core.
    await _freeProxyPort();

    final sniffing = sniffingFrom(config);
    final attempts = <_Attempt>[
      if (wholeSystem && !Platform.isMacOS)
        // Windows has its own engine and checks (WindowsTunnel); Linux keeps the
        // resolver-takeover ladder.
        if (Platform.isWindows)
          _Attempt(
            label: WindowsTunnel.label,
            tun: true,
            config: tunnelConfig(
              config,
              tunInbound: WindowsTunnel.inbound(sniffing: sniffing),
            ),
          )
        else
          for (final tun in DesktopTun.attempts(sniffing: sniffing))
            _Attempt(
              label: tun.label,
              tun: true,
              config: tunnelConfig(config, tun: tun),
            ),
      // Always the last attempt: the proxy carries what the TUN could not.
      _Attempt(
        label: 'system proxy',
        tun: false,
        config: tunnelConfig(config),
      ),
    ];

    final failures = <String>[];
    for (final attempt in attempts) {
      try {
        if (attempt.tun &&
            Platform.isWindows &&
            WindowsTunnel.wintunBeside(core) == null) {
          throw const DesktopTunnelException(
            'wintun.dll is missing next to the Xray core: reinstall MiliConfig '
            '(the installer puts the driver beside MiliConfig.exe).',
          );
        }
        await _launch(core, attempt.config);
        // Opening the proxy port only says the core loaded a config. On Windows the
        // whole system is tunneled only while the adapter is up and the default route
        // is inside it; if either is missing, every program is still on the open
        // internet, so this attempt falls back to the system proxy instead of
        // claiming a tunnel that is not there.
        if (attempt.tun && Platform.isWindows) {
          final state = await WindowsProbe.verify();
          if (!state.passed) {
            throw DesktopTunnelException(
              state.reason ?? 'Windows did not route traffic into the tunnel.',
            );
          }
        }
      } on DesktopTunnelException catch (e) {
        failures.add('${attempt.label}: ${_reason(e.message)}');
        await stop();
        continue;
      }
      _mode = attempt.tun ? TunnelMode.wholeSystem : TunnelMode.systemProxy;
      _note = switch (attempt.tun) {
        false when failures.isEmpty => null,
        false => 'Whole-system tunnel unavailable (${failures.last}). '
            'Using the system proxy instead.',
        true => 'Whole-system tunnel: every program goes through the VPN.',
      };
      return _mode;
    }
    throw DesktopTunnelException(
      'The Xray core could not start:\n${failures.join('\n')}',
    );
  }

  /// Stops the core if it runs; safe to call twice.
  Future<void> stop() async {
    final process = _process;
    _process = null;
    startedAt = null;
    _external = false;
    _mode = TunnelMode.off;
    if (process == null) return;
    // SIGTERM on Linux and macOS lets the core put the resolver back (autoSystemDnsToGateway);
    // on Windows the process ending removes the adapter with its routes and WFP filters.
    process.kill();
    try {
      await process.exitCode.timeout(const Duration(seconds: 6));
    } catch (_) {
      process.kill(ProcessSignal.sigkill);
    }
    _clearPid();
  }

  /// The config the desktop core runs: everything the Android build made, with the Android TUN
  /// inbound (fed by the VPN service) replaced by [tun] — or dropped when [tun] is null, which
  /// leaves only the proxy inbounds.
  static Map<String, dynamic> tunnelConfig(
    Map<String, dynamic> config, {
    DesktopTun? tun,
    Map<String, dynamic>? tunInbound,
  }) {
    final out = jsonDecode(jsonEncode(config)) as Map<String, dynamic>;
    final inbounds = <Map<String, dynamic>>[
      for (final inbound in (out['inbounds'] as List? ?? const <dynamic>[]))
        if (inbound is Map<String, dynamic>) inbound,
    ].where((inbound) => inbound['protocol'] != 'tun').toList();
    final replacement = tunInbound ?? tun?.inbound;
    if (replacement != null) inbounds.insert(0, replacement);
    out['inbounds'] = inbounds;
    return out;
  }

  /// The sniffing the Android config asked for (FakeDNS, QUIC, routeOnly), so the desktop TUN
  /// sees the same domains the phone's VPN service did.
  static Map<String, dynamic> sniffingFrom(Map<String, dynamic> config) {
    for (final inbound in (config['inbounds'] as List? ?? const <dynamic>[])) {
      if (inbound is! Map) continue;
      final sniffing = inbound['sniffing'];
      if (sniffing is Map && sniffing.isNotEmpty) {
        return jsonDecode(jsonEncode(sniffing)) as Map<String, dynamic>;
      }
    }
    return const <String, dynamic>{};
  }

  Future<void> _launch(String core, Map<String, dynamic> config) async {
    final dir = Directory(_runtimeDir())..createSync(recursive: true);
    _configFile = File('${dir.path}${Platform.pathSeparator}config.json');
    await _configFile!.writeAsString(
      const JsonEncoder.withIndent('  ').convert(config),
    );
    _log.clear();
    _add('Starting ${core.split(Platform.pathSeparator).last} …');

    final process = await Process.start(
      core,
      ['-c', _configFile!.path],
      workingDirectory: dir.path,
    );
    _process = process;
    _writePid(process.pid);
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_add);
    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_add);
    unawaited(
      process.exitCode.then((code) {
        if (identical(_process, process)) {
          // The core died on its own: the tunnel, its routes and the system proxy
          // are gone with it, so the app must stop calling itself protected.
          _process = null;
          startedAt = null;
          _mode = TunnelMode.off;
          _add('Core exited ($code).');
          onUnexpectedExit?.call(_reason(_tail()));
          return;
        }
        _add('Core exited ($code).');
      }),
    );

    await _waitForProxy();
    startedAt = DateTime.now();
  }

  /// The `wintun.dll` beside the bundled Xray core, which the Mihomo engine reuses for its
  /// own adapter; null when no core (or no driver) is installed.
  static String? wintunBesideBundledCore() {
    final core = findCore();
    return core == null ? null : WindowsTunnel.wintunBeside(core);
  }

  /// The bundled core: next to the executable in release builds (the installer puts it there),
  /// in the app data folder after an in-app download, or on PATH for development.
  static String? findCore() {
    final name = Platform.isWindows ? 'xray.exe' : 'xray';
    final override = corePathOverride;
    if (override != null && File(override).existsSync()) return override;
    final candidates = <String>[
      '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}$name',
      '${Directory.current.path}${Platform.pathSeparator}$name',
      '${Directory.current.path}${Platform.pathSeparator}assets'
          '${Platform.pathSeparator}bin${Platform.pathSeparator}$name',
      '${_dataRoot()}${Platform.pathSeparator}$name',
    ];
    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    // Last resort: an xray the user already has installed.
    try {
      final lookup = Process.runSync(
        Platform.isWindows ? 'where' : 'which',
        [name],
        runInShell: true,
      );
      final found = '${lookup.stdout}'.trim().split('\n').first.trim();
      if (lookup.exitCode == 0 && found.isNotEmpty && File(found).existsSync()) {
        return found;
      }
    } catch (_) {
      // No shell lookup available; the message below says what to do.
    }
    return null;
  }

  /// Waits until the proxy port accepts connections; the core also exits on a bad config or
  /// when the TUN device cannot be created, which is how the fallback is chosen.
  Future<void> _waitForProxy() async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (DateTime.now().isBefore(deadline)) {
      if (_process == null) {
        throw DesktopTunnelException(
          'The Xray core stopped while starting:\n${_tail()}',
        );
      }
      try {
        final socket = await Socket.connect(
          '127.0.0.1',
          proxyPort,
          timeout: const Duration(milliseconds: 350),
        );
        socket.destroy();
        return;
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    await stop();
    throw DesktopTunnelException(
      'The Xray core did not open 127.0.0.1:$proxyPort in time:\n${_tail()}',
    );
  }

  /// A core left behind by a crash keeps the system's routes pointed at a dead tunnel and holds
  /// the proxy port. Kill only the pid this app wrote, and only while it is still a core, never
  /// another program's xray.
  static Future<void> _killStaleCore() async {
    try {
      final file = _pidFile();
      if (!file.existsSync()) return;
      final pid = int.tryParse(file.readAsStringSync().trim());
      file.deleteSync();
      // The pid file is only written with the core's pid, and [_looksLikeCore] checks
      // it is still an xray before anything is killed.
      if (pid == null || pid <= 0) return;
      if (!_looksLikeCore(pid)) return;
      if (Platform.isWindows) {
        await Process.run('taskkill', ['/PID', '$pid', '/T', '/F']);
      } else {
        await Process.run('kill', ['$pid']);
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    } catch (_) {
      // Nothing to clean up, or no permission to: the start below reports the real problem.
    }
  }

  /// Kills the core that listens on [proxyPort] when it is provably Xray, so a start never
  /// fails on a port a crashed session left behind.
  static Future<void> _freeProxyPort() async {
    try {
      final pid = await _pidOnPort(proxyPort);
      if (pid == null || pid <= 0) return;
      if (!_looksLikeCore(pid)) return;
      if (Platform.isWindows) {
        await Process.run('taskkill', ['/PID', '$pid', '/T', '/F']);
      } else {
        await Process.run('kill', ['$pid']);
      }
      await Future<void>.delayed(const Duration(milliseconds: 600));
    } catch (_) {
      // No permission or no tool: the start below reports the real problem.
    }
  }

  /// The pid listening on [port] (`netstat` on Windows, `ss`/`netstat` on Linux), or null.
  static Future<int?> _pidOnPort(int port) async {
    if (Platform.isWindows) {
      final result = await Process.run('netstat', ['-ano', '-p', 'TCP']);
      for (final line in '${result.stdout}'.split('\n')) {
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length < 5) continue;
        if (!parts[1].endsWith(':$port')) continue;
        if (!parts[3].toUpperCase().contains('LISTEN')) continue;
        return int.tryParse(parts.last);
      }
      return null;
    }
    for (final command in const [
      ['ss', '-lptnH'],
      ['netstat', '-lptn'],
    ]) {
      try {
        final result = await Process.run(command.first, command.sublist(1));
        if (result.exitCode != 0) continue;
        for (final line in '${result.stdout}'.split('\n')) {
          if (!line.contains(':$port ')) continue;
          final match = RegExp(r'pid=(\d+)').firstMatch(line);
          if (match != null) return int.tryParse(match.group(1)!);
        }
      } catch (_) {
        // Try the next tool.
      }
    }
    return null;
  }

  static bool _looksLikeCore(int pid) {
    try {
      if (Platform.isWindows) {
        final result = Process.runSync('tasklist', [
          '/FI',
          'PID eq $pid',
          '/FO',
          'CSV',
          '/NH',
        ]);
        return '${result.stdout}'.toLowerCase().contains('xray');
      }
      final comm = File('/proc/$pid/comm');
      return comm.existsSync() && comm.readAsStringSync().trim() == 'xray';
    } catch (_) {
      return false;
    }
  }

  static void _writePid(int pid) {
    try {
      _pidFile().writeAsStringSync('$pid');
    } catch (_) {
      // A read-only profile only costs the crash cleanup, not the tunnel.
    }
  }

  static void _clearPid() {
    try {
      final file = _pidFile();
      if (file.existsSync()) file.deleteSync();
    } catch (_) {
      // Same as above.
    }
  }

  static File _pidFile() =>
      File('${_runtimeDir()}${Platform.pathSeparator}core.pid');

  /// What actually went wrong: the core's last real line, without its timestamp.
  ///
  /// "Core exited (23)" only says the process ended. The line that says *why* (a port
  /// already in use, a rejected config, a missing driver) comes before it, so a reason
  /// that is just the exit line falls back to the last line with content instead.
  static String _reason(String message) {
    final exitLine = RegExp(r'^Core exited \(\d+\)\.?$');
    final lines = message
        .split('\n')
        .map(
          (line) => line
              .trim()
              .replaceFirst(
                RegExp(r'^\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2}(\.\d+)?\s*'),
                '',
              ),
        )
        .where((line) => line.isNotEmpty && !exitLine.hasMatch(line))
        .toList();
    if (lines.isEmpty) return message;
    return lines.last;
  }

  String _tail([int lines = 6]) {
    if (_log.isEmpty) return '(no output)';
    final from = _log.length > lines ? _log.length - lines : 0;
    return _log.sublist(from).join('\n');
  }

  void _add(String line) {
    if (line.trim().isEmpty) return;
    _log.add(line);
    if (_log.length > 400) _log.removeRange(0, _log.length - 400);
  }

  static String _runtimeDir() =>
      '${_dataRoot()}${Platform.pathSeparator}runtime';

  /// Where the desktop build keeps its own files: the XDG config dir on Linux, APPDATA on
  /// Windows.
  static String _dataRoot() {
    final env = Platform.environment;
    if (Platform.isWindows) {
      final appData = env['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        return '$appData${Platform.pathSeparator}MiliConfig';
      }
      return '${env['USERPROFILE'] ?? '.'}${Platform.pathSeparator}MiliConfig';
    }
    final xdg = env['XDG_CONFIG_HOME'];
    if (xdg != null && xdg.isNotEmpty) {
      return '$xdg${Platform.pathSeparator}miliconfig';
    }
    return '${env['HOME'] ?? '.'}${Platform.pathSeparator}.config'
        '${Platform.pathSeparator}miliconfig';
  }
}

/// The TUN inbound that takes the whole system, built for the running platform.
///
/// Xray creates the interface, installs the default routes, binds its own outbound sockets to
/// the physical interface (otherwise the proxy's own connection to the server would be routed
/// back into the tunnel and loop) and, on Windows, blocks traffic that would slip around the
/// interface (DNS, an IP version without routes).
class DesktopTun {
  final bool windows;

  /// Linux only: point the system resolver at the TUN. Needs systemd-resolved, so it is a
  /// separate attempt the caller can drop.
  final bool systemDns;
  final Map<String, dynamic> sniffing;

  const DesktopTun({
    required this.windows,
    this.systemDns = false,
    this.sniffing = const <String, dynamic>{},
  });

  /// The TUN addresses, in a range that does not collide with home routers.
  static const gateway = '172.19.0.1/30';

  /// The resolver the adapter hands Windows; inside [gateway], so queries enter the tunnel.
  static const dns = '172.19.0.2';

  String get label => switch ((windows, systemDns)) {
    (true, _) => 'whole-system tunnel',
    (false, true) => 'whole-system tunnel with system DNS',
    _ => 'whole-system tunnel',
  };

  Map<String, dynamic> get inbound => windows
      // One definition for Windows: the engine the app actually runs there.
      ? WindowsTunnel.inbound(sniffing: sniffing)
      : {
          'tag': 'tun',
          'protocol': 'tun',
          'settings': {
            'name': 'miliconfig0',
            'desc': 'MiliConfig',
            'mtu': 1500,
            'gateway': [gateway],
            'autoSystemRoutingTable': ['0.0.0.0/0', '::/0'],
            'autoOutboundsInterface': 'auto',
            if (systemDns) 'autoSystemDnsToGateway': true,
          },
          if (sniffing.isNotEmpty) 'sniffing': sniffing,
        };

  /// The profiles to try, best first. Windows takes one; Linux tries the resolver takeover and
  /// then plain routes, which works on distributions without systemd-resolved.
  static List<DesktopTun> attempts({
    Map<String, dynamic> sniffing = const <String, dynamic>{},
  }) {
    if (Platform.isWindows) {
      return [DesktopTun(windows: true, sniffing: sniffing)];
    }
    return [
      DesktopTun(windows: false, systemDns: true, sniffing: sniffing),
      DesktopTun(windows: false, sniffing: sniffing),
    ];
  }
}

class _Attempt {
  final String label;
  final bool tun;
  final Map<String, dynamic> config;
  const _Attempt({
    required this.label,
    required this.tun,
    required this.config,
  });
}

class DesktopTunnelException implements Exception {
  final String message;
  const DesktopTunnelException(this.message);

  @override
  String toString() => message;
}
