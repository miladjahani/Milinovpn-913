import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'windows_tunnel.dart';

/// Thrown when a native Windows engine is missing or refuses to start.
class WindowsEngineException implements Exception {
  final String message;
  const WindowsEngineException(this.message);

  @override
  String toString() => message;
}

/// The native processes that give the Windows build the exits Android runs
/// inside its VPN service.
///
/// Android ships Tor and Psiphon as `.so` executables and Mihomo as a library;
/// Windows runs the real `.exe` builds of the same engines next to the app:
///
///   engines\tor\tor.exe       Tor Project's Windows expert bundle
///   engines\tor\tlyrebird.exe its obfs4 / meek / snowflake / webtunnel transports
///   engines\mihomo\mihomo.exe the Clash.Meta core NekoBox and Throne use
///
/// [WindowsTor] and [WindowsMihomo] start and watch them; the ports are the ones
/// [XrayConfigBuilder] already uses on Android, so the same config and routing
/// work on both platforms.
class WindowsEngines {
  const WindowsEngines._();

  /// Xray's `tor-in` inbound (see XrayConfigBuilder.exitUpstreamPort).
  static const torUpstreamPort = 10828;

  /// Tor's SOCKS5 proxy, Xray's exit outbound (XrayConfigBuilder.exitPort).
  static const torSocksPort = 10829;

  /// Tor's DNSPort, the remote DNS of the Tor connection type.
  static const torDnsPort = 10830;

  /// Tor's control port: bootstrap progress and circuit status.
  static const torControlPort = 10831;

  /// Mihomo's mixed inbound (the same port as the Android Mihomo tab).
  static const mihomoMixedPort = 7892;

  /// Mihomo's own API, used by the checks page.
  static const mihomoControllerPort = 9090;

  /// The adapter Mihomo's TUN creates. Frozen: the checks page and the route
  /// probe look it up by name.
  static const mihomoAdapter = 'MiliMihomo';

  static bool get isWindows => Platform.isWindows;

  static String join(List<String> parts) => parts.join(Platform.pathSeparator);

  /// An engine file next to the executable (where the installer puts it), in a
  /// development checkout, or in the per-user engine folder.
  static String? locate(List<String> relative) {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final places = <String>[
      join([exeDir, ...relative]),
      join([Directory.current.path, ...relative]),
      if (relative.length > 1)
        join([Directory.current.path, 'assets', 'bin', ...relative.skip(1)]),
    ];
    for (final path in places) {
      if (File(path).existsSync()) return path;
    }
    // A single bare name: fall back to PATH, for a tor/mihomo the user installed.
    if (relative.length == 1) {
      try {
        final lookup = Process.runSync('where', [relative.first], runInShell: true);
        final found = '${lookup.stdout}'.trim().split('\n').first.trim();
        if (lookup.exitCode == 0 && found.isNotEmpty && File(found).existsSync()) {
          return found;
        }
      } catch (_) {
        // No shell lookup available; the caller reports what is missing.
      }
    }
    return null;
  }

  static String? torExecutable() =>
      locate(['engines', 'tor', 'tor.exe']) ?? locate(['tor.exe']);

  static String? lyrebirdExecutable() =>
      locate(['engines', 'tor', 'lyrebird.exe']) ?? locate(['lyrebird.exe']);

  static String? mihomoExecutable() =>
      locate(['engines', 'mihomo', 'mihomo.exe']) ?? locate(['mihomo.exe']);

  /// Tor's GeoIP databases, shipped in the expert bundle next to tor.exe.
  static String? torDataFile(String name) {
    final tor = torExecutable();
    if (tor == null) return null;
    final root = File(tor).parent.path;
    for (final candidate in [
      join([root, 'data', name]),
      join([root, name]),
    ]) {
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  /// Reads an engine's version, for the tunnel checks page.
  static Future<String?> version(
    String executable, {
    List<String> arguments = const ['--version'],
  }) async {
    try {
      final result = await Process.run(
        executable,
        arguments,
      ).timeout(const Duration(seconds: 6));
      final lines = '${result.stdout}\n${result.stderr}'
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty);
      return lines.isEmpty ? null : lines.first;
    } catch (_) {
      return null;
    }
  }

  /// A writable working directory for an engine.
  ///
  /// ProgramData comes first: it has no spaces in its path (torrc keeps the
  /// plugin command unquoted) and the app already runs elevated for the TUN.
  /// A standard account falls back to its own profile.
  static Directory runtimeDir(String engine) {
    final candidates = <String>[
      if ((Platform.environment['ProgramData'] ?? '').isNotEmpty)
        join([Platform.environment['ProgramData']!, 'MiliConfig', 'engines', engine]),
      if ((Platform.environment['LOCALAPPDATA'] ?? '').isNotEmpty)
        join([Platform.environment['LOCALAPPDATA']!, 'MiliConfig', 'engines', engine]),
      join([Directory.systemTemp.path, 'miliconfig-engines', engine]),
    ];
    for (final path in candidates) {
      try {
        final dir = Directory(path)..createSync(recursive: true);
        final probe = File(join([dir.path, '.write-test']))..writeAsStringSync('');
        probe.deleteSync();
        return dir;
      } catch (_) {
        // Not writable (or no permission): try the next place.
      }
    }
    throw const WindowsEngineException(
      'No writable folder for the tunnel engines.',
    );
  }

  /// Adds Xray's `tor-in` inbound to [config] and routes it direct.
  ///
  /// Tor's own relay connections must not enter the TUN: they are handed to this
  /// loopback inbound, and Xray's freedom outbound is bound to the physical
  /// interface, so the tunnel never dials itself. The Tor connection type's
  /// config has no `tor-in` (Android lets Tor connect outside the VPN), which is
  /// why the Windows path adds it; a chained Tor exit already has it, and this
  /// only makes sure its rule is first.
  static Map<String, dynamic> withTorUpstream(Map<String, dynamic> config) {
    final out = jsonDecode(jsonEncode(config)) as Map<String, dynamic>;
    final inbounds = <Map<String, dynamic>>[
      for (final inbound in (out['inbounds'] as List? ?? const <dynamic>[]))
        if (inbound is Map) Map<String, dynamic>.from(inbound),
    ];
    if (!inbounds.any((inbound) => inbound['tag'] == 'tor-in')) {
      inbounds.add(<String, dynamic>{
        'tag': 'tor-in',
        'listen': '127.0.0.1',
        'port': torUpstreamPort,
        'protocol': 'socks',
        'settings': <String, dynamic>{
          'auth': 'noauth',
          'udp': false,
          'ip': '127.0.0.1',
        },
      });
    }
    out['inbounds'] = inbounds;
    final routing = out['routing'];
    if (routing is Map) {
      final rules = <Map<String, dynamic>>[
        for (final rule in (routing['rules'] as List? ?? const <dynamic>[]))
          if (rule is Map) Map<String, dynamic>.from(rule),
      ]..removeWhere(
        (rule) =>
            rule['inboundTag'] is List &&
            (rule['inboundTag'] as List).contains('tor-in'),
      );
      rules.insert(0, <String, dynamic>{
        'type': 'field',
        'inboundTag': ['tor-in'],
        'outboundTag': 'direct',
      });
      routing['rules'] = rules;
    }
    return out;
  }

  /// Copies [source] into [dir] unless the same file is already there.
  static String stage(String source, Directory dir, String name) {
    final target = File(join([dir.path, name]));
    final from = File(source);
    try {
      if (!target.existsSync() || target.lengthSync() != from.lengthSync()) {
        from.copySync(target.path);
      }
    } catch (e) {
      throw WindowsEngineException('Could not prepare $name: $e');
    }
    return target.path;
  }
}

/// Builds Tor's torrc for this machine. Pure, so the exact file is tested
/// without Windows.
class TorConfig {
  const TorConfig._();

  /// The `Bridge` lines for the chosen option.
  ///
  /// [option] is a `torBridges` key (`direct`, `custom`, `obfs4`, `snowflake`,
  /// `snowflake-amp`, `meek`); [builtIn] holds Tor Project's bundled bridges
  /// grouped by transport (see [groupBridges]).
  static List<String> bridges({
    required String option,
    List<String> custom = const [],
    Map<String, List<String>> builtIn = const {},
  }) {
    switch (option) {
      case 'direct':
      case '':
        return const [];
      case 'custom':
        if (custom.isEmpty) {
          throw const WindowsEngineException(
            'No custom Tor bridges saved: add them in Settings → Tor bridges.',
          );
        }
        return [for (final line in custom) line.trim()];
      case 'snowflake-amp':
        final snowflake = builtIn['snowflake'] ?? const <String>[];
        if (snowflake.isEmpty) {
          return const [];
        }
        return [for (final line in snowflake) snowflakeAmp(line)];
      case 'meek':
        final meek = builtIn['meek'] ?? builtIn['meek_lite'] ?? const <String>[];
        if (meek.isEmpty) return const [];
        return [for (final line in meek) line.trim()];
      default:
        final list = builtIn[option] ?? const <String>[];
        return [for (final line in list) line.trim()];
    }
  }

  /// Splits a flat bridge list (assets/tor/bridges.json) into transports, with
  /// lyrebird's `meek_lite` folded into `meek`.
  static Map<String, List<String>> groupBridges(Iterable<String> lines) {
    final out = <String, List<String>>{};
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final transport = line.split(RegExp(r'\s+')).first.toLowerCase();
      final key = transport == 'meek_lite' ? 'meek' : transport;
      out.putIfAbsent(key, () => <String>[]).add(line);
    }
    return out;
  }

  /// Lyrebird takes no flags: the AMP-cache rendezvous is set on the bridge line.
  static String snowflakeAmp(String bridge) {
    final stripped = bridge.split(RegExp(r'\s+')).where((part) {
      final key = part.split('=').first;
      return key != 'url' && key != 'front' && key != 'fronts' && key != 'ampcache';
    }).join(' ');
    return '$stripped url=https://snowflake-broker.torproject.net/'
        ' ampcache=https://cdn.ampproject.org/ front=www.google.com';
  }

  /// The torrc for a direct or Xray-fed Tor.
  ///
  /// [upstream] is Xray's `tor-in` SOCKS inbound, which keeps Tor's own relay
  /// connections out of the TUN (Xray's outbounds are bound to the physical
  /// interface), so the tunnel cannot loop back into Tor.
  static String build({
    required String dataDir,
    required String logFile,
    String geoIp = '',
    String geoIp6 = '',
    String lyrebird = '',
    String region = '',
    bool viaXray = true,
    List<String> bridges = const [],
    int socksPort = WindowsEngines.torSocksPort,
    int dnsPort = WindowsEngines.torDnsPort,
    int controlPort = WindowsEngines.torControlPort,
    int upstreamPort = WindowsEngines.torUpstreamPort,
  }) {
    final lines = <String>[
      'DataDirectory "$dataDir"',
      // The exit's SOCKS5 proxy: Xray's exit outbound dials this.
      'SocksPort 127.0.0.1:$socksPort',
      // Names resolved at the exit, over an existing circuit.
      'DNSPort 127.0.0.1:$dnsPort',
      'ControlPort 127.0.0.1:$controlPort',
      'CookieAuthentication 1',
      if (geoIp.isNotEmpty) 'GeoIPFile "$geoIp"',
      if (geoIp6.isNotEmpty) 'GeoIPv6File "$geoIp6"',
      'Log notice file "$logFile"',
      'ClientOnly 1',
      'AvoidDiskWrites 1',
    ];
    if (region.isNotEmpty) {
      lines.addAll(['ExitNodes {${region.toLowerCase()}}', 'StrictNodes 1']);
    }
    if (viaXray) {
      lines.add('Socks5Proxy 127.0.0.1:$upstreamPort');
    }
    if (bridges.isNotEmpty) {
      if (lyrebird.isNotEmpty) {
        lines.addAll([
          'UseBridges 1',
          'ClientTransportPlugin meek_lite,obfs4,webtunnel exec $lyrebird',
          'ClientTransportPlugin snowflake exec $lyrebird',
        ]);
      } else {
        lines.add('UseBridges 1');
      }
      lines.addAll(bridges.map((line) => 'Bridge $line'));
    }
    return '${lines.join('\n')}\n';
  }
}

/// Tor as a Windows process: boots it, follows its control port until it is
/// ready, and stops it (with lyrebird) on disconnect.
class WindowsTor {
  Process? _process;
  bool _stopping = false;
  final List<String> _log = <String>[];

  /// Called when tor stops by itself (a crash, a blocked network), not through
  /// [stop].
  void Function(String reason)? onUnexpectedExit;

  bool get isRunning => _process != null;

  int? get pid => _process?.pid;

  /// Tor's output since the last start, for the checks page and error messages.
  List<String> get log => List.unmodifiable(_log);

  /// Starts tor.exe and waits until it finished bootstrapping.
  ///
  /// [bridgeOption] and [customBridges] mirror the Android Tor type. With
  /// [viaXray] (the default) Tor reaches its relays through Xray's `tor-in`
  /// inbound, which is what keeps a whole-system TUN from routing Tor into
  /// itself.
  Future<void> start({
    String? executable,
    String? lyrebird,
    String bridgeOption = 'direct',
    List<String> customBridges = const [],
    Map<String, List<String>> builtInBridges = const {},
    String region = '',
    bool viaXray = true,
  }) async {
    if (!WindowsEngines.isWindows) {
      throw const WindowsEngineException(
        'Tor runs as a Windows process only.',
      );
    }
    await stop();
    final source = executable ?? WindowsEngines.torExecutable();
    if (source == null) {
      throw const WindowsEngineException(
        'tor.exe is not installed. Reinstall MiliConfig (the installer ships '
        'Tor next to the app).',
      );
    }
    final work = WindowsEngines.runtimeDir('tor');
    final torExe = WindowsEngines.stage(source, work, 'tor.exe');
    final lyreSource = lyrebird ?? WindowsEngines.lyrebirdExecutable();
    final lyreExe = lyreSource == null
        ? ''
        : WindowsEngines.stage(lyreSource, work, 'lyrebird.exe');
    final geoIp = _stageData('geoip', work);
    final geoIp6 = _stageData('geoip6', work);
    final dataDir = Directory(WindowsEngines.join([work.path, 'data']))
      ..createSync(recursive: true);
    final logFile = WindowsEngines.join([work.path, 'tor.log']);
    // A cookie from the last run is stale; Tor writes a fresh one on start.
    final cookie = File(
      WindowsEngines.join([dataDir.path, 'control_auth_cookie']),
    );
    if (cookie.existsSync()) {
      try {
        cookie.deleteSync();
      } catch (_) {
        // Tor replaces it anyway.
      }
    }
    var bridges = TorConfig.bridges(
      option: bridgeOption,
      custom: customBridges,
      builtIn: builtInBridges,
    );
    // The shipped list is fetched for Iran and may not carry the exact transport
    // the user picked. Tor is useless without a reachable bridge there, so fall
    // back to any bundled bridge instead of trying a blocked direct connection.
    if (bridges.isEmpty &&
        bridgeOption != 'direct' &&
        bridgeOption != 'custom') {
      for (final group in builtInBridges.values) {
        if (group.isEmpty) continue;
        bridges = [for (final line in group) line.trim()];
        break;
      }
    }
    final configFile = File(WindowsEngines.join([work.path, 'torrc']));
    configFile.writeAsStringSync(
      TorConfig.build(
        dataDir: dataDir.path,
        logFile: logFile,
        geoIp: geoIp,
        geoIp6: geoIp6,
        lyrebird: lyreExe,
        region: region,
        viaXray: viaXray,
        bridges: bridges,
      ),
    );

    _log.clear();
    _add(
      'Starting tor.exe'
      '${bridges.isEmpty ? '' : ' with ${bridges.length} bridges'}'
      '${region.isEmpty ? '' : ' (exit $region)'} …',
    );
    final process = await Process.start(
      torExe,
      ['-f', configFile.path],
      workingDirectory: work.path,
    );
    _process = process;
    _stopping = false;
    process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(_add);
    process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(_add);
    unawaited(
      process.exitCode.then((code) {
        if (!identical(_process, process)) return;
        _process = null;
        _add('tor exited ($code).');
        if (!_stopping) {
          onUnexpectedExit?.call(_reason() ?? 'Tor stopped');
        }
      }),
    );
    try {
      await _waitBootstrap(dataDir);
    } catch (_) {
      await stop();
      rethrow;
    }
    _add('Tor is ready.');
  }

  String _stageData(String name, Directory work) {
    final source = WindowsEngines.torDataFile(name);
    if (source == null) return '';
    try {
      return WindowsEngines.stage(source, work, name);
    } catch (_) {
      return '';
    }
  }

  /// Waits for the control port to report a finished bootstrap.
  ///
  /// Tor's SOCKS port opens long before it can carry anything, so a socket test
  /// would call a still-bootstrapping Tor connected. The control port's
  /// `BOOTSTRAP PROGRESS` is the real signal.
  Future<void> _waitBootstrap(Directory dataDir) async {
    final cookie = File(
      WindowsEngines.join([dataDir.path, 'control_auth_cookie']),
    );
    final deadline = DateTime.now().add(const Duration(seconds: 180));
    var progress = 'starting';
    while (DateTime.now().isBefore(deadline)) {
      if (_process == null) {
        throw WindowsEngineException(
          'Tor stopped while starting:\n${_tail()}',
        );
      }
      if (cookie.existsSync() && cookie.lengthSync() == 32) {
        final phase = await _bootstrapProgress(cookie);
        if (phase != null) {
          progress = 'bootstrapped $phase%';
          if (phase >= 100) return;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    throw WindowsEngineException(
      'Tor did not finish bootstrapping ($progress):\n${_tail()}',
    );
  }

  /// One control-port round trip; null when it is not listening yet.
  Future<int?> _bootstrapProgress(File cookie) async {
    Socket? socket;
    StreamSubscription<String>? sub;
    final result = Completer<int?>();
    void finish(int? value) {
      if (!result.isCompleted) result.complete(value);
      sub?.cancel();
      socket?.destroy();
    }

    try {
      socket = await Socket.connect(
        '127.0.0.1',
        WindowsEngines.torControlPort,
        timeout: const Duration(milliseconds: 800),
      );
      final hex = cookie
          .readAsBytesSync()
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      socket.write('AUTHENTICATE $hex\r\nGETINFO status/bootstrap-phase\r\n');
      await socket.flush();
      final timer = Timer(const Duration(seconds: 3), () => finish(null));
      sub = socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              final match = RegExp(r'PROGRESS=(\d+)').firstMatch(line);
              if (match != null) {
                timer.cancel();
                finish(int.tryParse(match.group(1)!));
              } else if (line.startsWith('5')) {
                timer.cancel();
                finish(null);
              }
            },
            onError: (_) => finish(null),
            onDone: () => finish(null),
            cancelOnError: true,
          );
      return await result.future;
    } catch (_) {
      finish(null);
      return result.future;
    }
  }

  /// Stops tor and its pluggable transports; safe to call twice.
  Future<void> stop() async {
    final process = _process;
    if (process == null) return;
    _stopping = true;
    _process = null;
    if (WindowsEngines.isWindows) {
      try {
        await Process.run(
          'taskkill',
          ['/PID', '${process.pid}', '/T', '/F'],
        ).timeout(const Duration(seconds: 5));
      } catch (_) {
        // taskkill unavailable: kill the process itself below.
      }
    }
    try {
      process.kill();
    } catch (_) {
      // Already gone.
    }
    try {
      await process.exitCode.timeout(const Duration(seconds: 4));
    } catch (_) {
      process.kill(ProcessSignal.sigkill);
    }
    _stopping = false;
  }

  String? _reason() {
    for (final line in _log.reversed) {
      if (line.contains('[err]')) {
        return line.substring(line.indexOf(']') + 1).trim();
      }
    }
    return _log.isEmpty ? null : _log.last;
  }

  String _tail([int lines = 8]) {
    if (_log.isEmpty) return '(no output)';
    final from = _log.length > lines ? _log.length - lines : 0;
    return _log.sublist(from).join('\n');
  }

  void _add(String line) {
    if (line.trim().isEmpty) return;
    _log.add(line);
    if (_log.length > 400) _log.removeRange(0, _log.length - 400);
  }
}

/// Mihomo as a Windows process, the way NekoBox and Throne run it: the core
/// owns a TUN adapter (auto-route, strict-route, DNS hijack) so every program
/// is tunneled, including the ones that ignore the system proxy.
class WindowsMihomo {
  Process? _process;
  bool _stopping = false;
  final List<String> _log = <String>[];

  void Function(String reason)? onUnexpectedExit;

  bool get isRunning => _process != null;

  List<String> get log => List.unmodifiable(_log);

  /// Starts mihomo with [yaml]; [wholeSystem] is true when the config enables
  /// its TUN. Returns after the mixed port answers, and, for the TUN, after
  /// Windows confirms the adapter carries the default route.
  Future<void> start(
    String yaml, {
    required bool wholeSystem,
    String? wintun,
  }) async {
    if (!WindowsEngines.isWindows) {
      throw const WindowsEngineException(
        'Mihomo runs as a Windows process only.',
      );
    }
    await stop();
    final source = WindowsEngines.mihomoExecutable();
    if (source == null) {
      throw const WindowsEngineException(
        'mihomo.exe is not installed. Reinstall MiliConfig (the installer '
        'ships Mihomo next to the app).',
      );
    }
    final work = WindowsEngines.runtimeDir('mihomo');
    final exe = WindowsEngines.stage(source, work, 'mihomo.exe');
    // The TUN adapter needs the same wintun driver Xray's tunnel uses.
    if (wholeSystem && wintun != null && File(wintun).existsSync()) {
      try {
        WindowsEngines.stage(wintun, work, 'wintun.dll');
      } catch (_) {
        // mihomo embeds a driver fallback in recent builds.
      }
    }
    final configFile = File(WindowsEngines.join([work.path, 'config.yaml']));
    configFile.writeAsStringSync(yaml);

    _log.clear();
    _add('Starting mihomo.exe (${wholeSystem ? 'TUN' : 'proxy'}) …');
    final process = await Process.start(
      exe,
      ['-d', work.path, '-f', configFile.path],
      workingDirectory: work.path,
    );
    _process = process;
    _stopping = false;
    process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(_add);
    process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(_add);
    unawaited(
      process.exitCode.then((code) {
        if (!identical(_process, process)) return;
        _process = null;
        _add('mihomo exited ($code).');
        if (!_stopping) {
          onUnexpectedExit?.call(_tail(3));
        }
      }),
    );
    try {
      await _waitForPort(WindowsEngines.mihomoMixedPort);
      if (wholeSystem) {
        await _waitForRoute();
      }
    } catch (_) {
      await stop();
      rethrow;
    }
  }

  Future<void> _waitForPort(int port) async {
    final deadline = DateTime.now().add(const Duration(seconds: 25));
    while (DateTime.now().isBefore(deadline)) {
      if (_process == null) {
        throw WindowsEngineException(
          'mihomo stopped while starting:\n${_tail()}',
        );
      }
      try {
        final socket = await Socket.connect(
          '127.0.0.1',
          port,
          timeout: const Duration(milliseconds: 400),
        );
        socket.destroy();
        return;
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    throw WindowsEngineException(
      'mihomo did not open 127.0.0.1:$port in time:\n${_tail()}',
    );
  }

  /// Windows needs a moment after the port opens to create the adapter and move
  /// the default route. A probe that cannot answer is accepted (as on the Xray
  /// path); a probe that says the route is still physical is a failure, and the
  /// caller falls back to the proxy.
  Future<void> _waitForRoute() async {
    final deadline = DateTime.now().add(const Duration(seconds: 12));
    while (DateTime.now().isBefore(deadline)) {
      if (_process == null) {
        throw WindowsEngineException(
          'mihomo stopped while creating the adapter:\n${_tail()}',
        );
      }
      final state = await WindowsProbe.verify(
        adapter: WindowsEngines.mihomoAdapter,
      );
      if (state.passed) return;
      await Future<void>.delayed(const Duration(milliseconds: 700));
    }
    throw WindowsEngineException(
      'Mihomo did not take the default route '
      '(run MiliConfig as administrator).',
    );
  }

  Future<void> stop() async {
    final process = _process;
    if (process == null) return;
    _stopping = true;
    _process = null;
    if (WindowsEngines.isWindows) {
      try {
        await Process.run(
          'taskkill',
          ['/PID', '${process.pid}', '/T', '/F'],
        ).timeout(const Duration(seconds: 5));
      } catch (_) {
        // Fall through to kill().
      }
    }
    try {
      process.kill();
    } catch (_) {
      // Already gone.
    }
    try {
      await process.exitCode.timeout(const Duration(seconds: 4));
    } catch (_) {
      process.kill(ProcessSignal.sigkill);
    }
    _stopping = false;
  }

  String _tail([int lines = 8]) {
    if (_log.isEmpty) return '(no output)';
    final from = _log.length > lines ? _log.length - lines : 0;
    return _log.sublist(from).join('\n');
  }

  void _add(String line) {
    if (line.trim().isEmpty) return;
    _log.add(line);
    if (_log.length > 400) _log.removeRange(0, _log.length - 400);
  }
}
