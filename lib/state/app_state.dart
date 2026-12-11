import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart' show PlatformException, rootBundle;
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../desktop/desktop_net.dart';
import '../desktop/elevation.dart';
import '../desktop/desktop_tunnel.dart';
import '../desktop/desktop_updater.dart';
import '../desktop/system_proxy.dart';
import '../desktop/windows_engines.dart';
import '../models/cf_account.dart';
import '../models/mihomo_profile.dart';
import '../models/mihomo_routes.dart';
import '../services/mihomo_controller.dart';
import '../services/mihomo_connectivity_probe.dart';
import '../services/mihomo_quality_monitor.dart';
import '../services/mihomo_self_heal.dart';
import '../models/settings.dart';
import '../models/theme_color.dart';
import '../platform_support.dart';
import '../services/chain_proxy.dart';
import '../services/cloudflare_api.dart';
import '../services/easy_mode.dart';
import '../services/geo_assets.dart';
import '../services/local_proxy.dart';
import '../services/masque.dart';
import '../services/mihomo_channel.dart';
import '../services/mili_ip_pool.dart';
import '../services/mili_live_scanner.dart';
import '../services/mitm_ca.dart';
import '../services/cloudflare_client.dart';
import '../services/my_ip.dart';
import '../services/net_errors.dart';
import '../services/proton.dart';
import '../services/tor_bridges.dart';
import '../services/update_installer.dart';
import '../services/updates.dart';
import '../services/vpn_channel.dart';
import '../services/warp.dart';
import '../services/xray_config.dart';
import '../version.dart';

/// The app's state. Settings live in three stores (see models/settings.dart): the profile,
/// [device] (this phone only) and secrets (the Cloudflare accounts with their tokens, UUIDs
/// and deployments, encrypted). Each deployment has its own VLESS settings.
class AppState extends ChangeNotifier {
  static const _kProfile = 'profile';
  static const _kDevice = 'device';
  static const _kSecretAccounts = 'cloudflareAccounts';
  static const _kMihomoSubs = 'mihomoSubscriptions';
  static const _kMihomoRoutes = 'mihomoRoutes';
  static const _kMihomoProviderInfo = 'mihomoProviderInfo';
  static const _kProtonIdentity = 'protonIdentity';
  static const _kProtonProfiles = 'protonProfiles';
  static const _kProtonCertificate = 'protonCertificateExpiry';

  late SharedPreferences _prefs;
  bool _ready = false;
  final _secrets = const FlutterSecureStorage();

  /// Persistence is ready; widget tests build the state without calling [init].
  bool get isReady => _ready;

  /// The stored profile, without the VLESS part (that's each deployment's).
  Profile _stored = const Profile();
  Profile? _profile;

  /// How configs are built: the stored profile with the selected deployment's VLESS settings.
  Profile get profile => _profile ??= _stored.updated('vless', vless.toJson());

  DeviceSettings device = const DeviceSettings();

  /// Cloudflare accounts saved on this device, each with the deployments this install made in
  /// it (secret: tokens and UUIDs).
  List<SavedCfAccount> cfAccounts = [];

  /// The independent Mihomo engine's subscriptions. Kept encrypted like the
  /// Cloudflare credentials because subscription URLs often carry tokens.
  List<MihomoSubscription> mihomoSubscriptions = [];

  /// The Mihomo engine's routes (AI, streaming, development, social, global),
  /// each with its own node. Not secret: it holds names and domains only.
  MihomoRoutes mihomoRoutes = MihomoRoutes.defaults;

  /// The usage and expiry the subscription panels last reported, by URL.
  Map<String, MihomoProviderInfo> mihomoProviderInfo = const {};

  /// Every deployment of the accounts in use: those with both Workers and Pages deployed.
  List<({SavedCfAccount account, Deployment deployment})> get deployments => [
    for (final a in cfAccounts.where((a) => a.isComplete))
      for (final d in a.deployments) (account: a, deployment: d),
  ];

  /// How [DeviceSettings.deployment] names a deployment.
  static String deploymentKey(SavedCfAccount a, Deployment d) =>
      '${a.id}/${d.type.name}';

  /// The deployment Worker mode connects to and Settings → VLESS edits (the first by default).
  ({SavedCfAccount account, Deployment deployment})? get selected {
    final all = deployments;
    return all
            .where(
              (e) =>
                  deploymentKey(e.account, e.deployment) == device.deployment,
            )
            .firstOrNull ??
        all.firstOrNull;
  }

  void selectDeployment(SavedCfAccount a, Deployment d) =>
      write('device.deployment', deploymentKey(a, d));

  /// Uses [a], with the same deployment type as now when it has one.
  void selectAccount(SavedCfAccount a) => selectDeployment(
    a,
    a.deployment(selected?.deployment.type ?? WorkerType.workers) ??
        a.deployments.first,
  );

  /// The selected deployment's VLESS settings.
  VlessSettings get vless =>
      selected?.deployment.vless ?? const VlessSettings();

  /// The selected deployment, as configs use it.
  ActiveWorker? get worker {
    final s = selected;
    if (s == null) return null;
    final d = s.deployment;
    return ActiveWorker(
      accountId: s.account.id,
      name: d.name,
      type: d.type,
      host: d.host,
      customDomain: d.customDomain,
    );
  }

  /// The selected deployment's VLESS UUID.
  String? get workerUuid => selected?.account.uuid;

  /// Default private DoH endpoints used before the DNS settings page has saved selections.
  List<String> get defaultPrivateDnsServers {
    if (profile.serverless.dnsSettings.fakeSniServers) return const [];
    final current = selected;
    final id = workerUuid;
    if (current == null || id == null) return const [];
    final customDomain = worker?.customDomain;
    return {
      for (final entry in deployments.where(
        (entry) => entry.account.id == current.account.id,
      ))
        'https://${entry.deployment.host}/$id',
      if (customDomain != null) 'https://$customDomain/$id',
    }.toList();
  }

  /// App theme colour, light/dark mode, font and text scale. Separate notifiers so only the
  /// theme rebuilds when appearance changes.
  final themeColor = ValueNotifier(ThemeColor.neon);
  final themeMode = ValueNotifier(ThemeMode.system);
  final fontFamily = ValueNotifier<String>('system');
  final fontScale = ValueNotifier<double>(1.0);
  final motionEnabled = ValueNotifier<bool>(true);
  final pageTransition = ValueNotifier<String>('fade');
  final tabTransition = ValueNotifier<String>('slide');
  final meshBackground = ValueNotifier<bool>(true);

  VpnStatus status = VpnStatus.disconnected;

  /// The desktop tunnel: Xray-core as a child process instead of the Android VPN service.
  final DesktopTunnel desktopTunnel = DesktopTunnel();

  /// Windows' own Tor and Mihomo processes (no-ops on other platforms).
  final WindowsTor windowsTor = WindowsTor();
  final WindowsMihomo windowsMihomo = WindowsMihomo();
  String? error;
  DateTime? connectedAt;

  /// The latest release, when it is newer than this install. The home shell shows a banner;
  /// Settings can check again or install it without leaving the app.
  AppUpdate? availableUpdate;
  bool checkingUpdate = false;
  bool downloadingUpdate = false;
  double updateProgress = 0;
  String? updateError;

  /// Settings changed while connected; reconnect to apply them.
  bool needsReconnect = false;

  /// What the Psiphon / Tor exit is doing (progress while connecting, or reconnecting).
  String? exitDetail;

  /// The setup wizard is installing or showing its last page: keep it on screen even
  /// though a worker now exists.
  bool setupInProgress = false;

  /// Whether the app still needs the setup wizard: never finished (installs from before the
  /// flag count as finished when they have a deployment), or showing its last page.
  bool get needsSetup =>
      (!device.setupDone && deployments.isEmpty) || setupInProgress;

  /// Marks the wizard finished and leaves it.
  void finishSetup() {
    setupInProgress = false;
    write('device.setupDone', true);
  }

  void setSetupInProgress(bool value) {
    if (setupInProgress == value) return;
    setupInProgress = value;
    notifyListeners();
  }

  int upSpeed = 0;
  int downSpeed = 0;

  /// Bytes sent/received since the current connection started.
  int totalUp = 0;
  int totalDown = 0;
  int? pingMs;
  bool pinging = false;

  /// Exit IPs seen by Cloudflare-hosted and other sites (while connected).
  MyIps? myIps;
  bool loadingIps = false;

  /// The phone's own address before the tunnel, used by the smart engine to
  /// prove that the exit really changed.
  IpInfo? directIpInfo;

  /// Proton VPN without an account: one identity for every profile, and the
  /// free endpoints that identity is registered with.
  ProtonIdentity? protonIdentity;
  List<ProtonProfile> protonProfiles = [];
  DateTime? protonCertificateExpiry;
  bool protonGenerating = false;
  ProtonStage? protonStage;
  String? protonError;

  /// The last generation fell back to the bundled node list (the live API was
  /// unreachable, but the stored certificate is still valid).
  bool protonUsingBundled = false;

  /// Smart connect: the stage shown under the connect button, and whether a run
  /// is in flight.
  EasyStage easyStage = EasyStage.idle;
  String easyDetail = '';
  bool easyRunning = false;
  EasyCandidate? easyChoice;

  /// This phone's address on Wi-Fi / hotspot / USB tethering (null on mobile data only).
  String? lanIp;

  /// Workers requests in the last 24 hours for the active worker's account.
  ({int total, int worker})? usage;
  bool loadingUsage = false;
  String? usageError;

  StreamSubscription<VpnStateEvent>? _stateSub;
  StreamSubscription<MihomoStateEvent>? _mihomoStateSub;
  Timer? _trafficTimer;
  Timer? _lanTimer;
  bool _trafficBusy = false;
  String? _activeEngine;
  bool _mihomoInternetVerified = false;
  Timer? _mihomoQualityTimer;
  bool _mihomoQualityBusy = false;
  MihomoQualitySample? mihomoQuality;
  String? _lastMihomoExitIp;
  int mihomoConsecutiveQualityFailures = 0;
  int _mihomoQualityGeneration = 0;
  bool _mihomoRecoveryBusy = false;
  DateTime? _mihomoRecoveryAllowedAt;
  int _mihomoRecoveryCount = 0;
  String? _mihomoControllerSecret;

  bool get isConnected => status == VpnStatus.connected;
  bool get isBusy =>
      status == VpnStatus.connecting || status == VpnStatus.disconnecting;

  /// The selected core; both cores share the same connection card and status.
  String get engine => device.engine;
  bool get isMihomo => engine == 'mihomo';

  /// Port exposed by the engine that actually owns the current connection.
  /// Do not infer this from mutable device settings while a tunnel is running.
  int? get activeProxyPort {
    if (!isConnected && !isBusy) return null;
    final active = _activeEngine ?? engine;
    return active == 'mihomo'
        ? WindowsEngines.mihomoMixedPort
        : LocalProxy.port;
  }

  // region connection type

  /// The connection types that can be used: Worker with an account that has both deployments,
  /// WARP / MASQUE once registered; Psiphon, Tor and Serverless always.
  List<ConnectionMode> get availableModes => [
    for (final m in const [
      ConnectionMode.worker,
      ConnectionMode.masque,
      ConnectionMode.warp,
      ConnectionMode.psiphon,
      ConnectionMode.tor,
      ConnectionMode.serverless,
      ConnectionMode.node,
    ])
      if (switch (m) {
        ConnectionMode.worker => deployments.isNotEmpty,
        ConnectionMode.warp => profile.warp.account != null,
        ConnectionMode.masque => profile.masque.account != null,
        ConnectionMode.node => profile.chains.isNotEmpty,
        _ => true,
      })
        m,
  ];

  /// The chosen type, or the first available one when it can't be used (yet).
  ConnectionMode get mode {
    final chosen =
        ConnectionMode.values.asNameMap()[device.connectionType] ??
        ConnectionMode.worker;
    final available = availableModes;
    return available.contains(chosen) ? chosen : available.first;
  }

  /// Types with a Mode row on the home page: Worker's and WARP's variant, Serverless's mode or
  /// Tor's bridge.
  bool get hasModeOption =>
      mode.hasVariants ||
      mode == ConnectionMode.masque ||
      mode == ConnectionMode.serverless ||
      mode == ConnectionMode.tor;

  /// The current type's variant (Worker and WARP; [ConnectionVariant.normal] for the others).
  ConnectionVariant get variant {
    final name = switch (mode) {
      ConnectionMode.worker => device.workerVariant,
      ConnectionMode.warp => device.warpVariant,
      _ => null,
    };
    return ConnectionVariant.values.asNameMap()[name] ??
        ConnectionVariant.normal;
  }

  /// Proxy mode: only the local SOCKS/HTTP proxy, no VPN.
  bool get proxyMode => device.appMode == AppMode.proxy;

  void setMode(ConnectionMode value) =>
      write('device.connection.type', value.name);

  /// Switches the current type's (Worker / WARP) variant.
  void setVariant(ConnectionVariant value) {
    if (!mode.hasVariants) return;
    write('device.connection.${mode.name}Variant', value.name);
  }

  MasqueVariant get masqueVariant => XrayConfigBuilder.masqueVariantOf(device);

  void setMasqueVariant(MasqueVariant value) =>
      write('device.connection.masqueVariant', value.name);

  ServerlessMode get serverlessMode =>
      XrayConfigBuilder.serverlessModeOf(device);

  void setServerlessMode(ServerlessMode value) =>
      write('device.connection.serverlessMode', value.name);

  /// Domain Fronting's CA files (miliconfig-cert.crt / .key) are on this device.
  Future<bool> hasMitmCa() => VpnChannel.mitmCaExists();

  /// Creates Domain Fronting's CA on first use, then opens Android's CA install. Returns where
  /// miliconfig-cert.crt was saved (Android 11+), or null.
  Future<String?> installMitmCa() async {
    if (!await VpnChannel.mitmCaExists()) {
      await VpnChannel.saveMitmCa(await Isolate.run(MitmCa.generate));
    }
    return VpnChannel.installMitmCa();
  }

  void setAppMode(AppMode value) => write('device.appMode', value.name);

  /// The exit node in use with the current type (chosen per type; Serverless has no chain proxy).
  ExitNode get exitNode =>
      XrayConfigBuilder.exitFor(mode, device, profile.chains);

  void setExitNode(ExitNode value) =>
      write('device.exit.nodes.${mode.name}', value.name);

  /// The chain proxies the current type can carry, and the one it exits through.
  List<ChainProxy> get usableChains =>
      XrayConfigBuilder.chainsFor(mode, profile.chains);
  ChainProxy? get exitChain =>
      XrayConfigBuilder.chainFor(mode, device, profile.chains);

  /// The proxy node used by Node mode (a standalone client connection).
  ChainProxy? get nodeChain => exitChain;

  void setNode(ChainProxy chain) =>
      write('device.exit.chains.node', chain.id);

  void setExitChain(ChainProxy chain) =>
      write('device.exit.chains.${mode.name}', chain.id);

  /// Adds chain proxies (Settings → Chain proxies).
  void addChains(List<ChainProxy> chains) => write('chains', [
    for (final c in [...profile.chains, ...chains]) c.toJson(),
  ]);

  void deleteChain(ChainProxy chain) => write('chains', [
    for (final c in profile.chains)
      if (c.id != chain.id) c.toJson(),
  ]);

  /// [region]: an exitRegions code, or empty for the fastest (any region).
  void setExitRegion(String region) => write('device.exit.region', region);

  /// Tor type: a torBridges name.
  void setTorBridge(String bridge) =>
      write('device.connection.torBridge', bridge);

  /// Switches the main connection between the Xray and Mihomo cores. A live
  /// session is stopped first so the two VPN services can never fight over TUN.
  Future<void> setEngine(String value) async {
    if (value == engine || !const {'xray', 'mihomo'}.contains(value)) return;
    if (status != VpnStatus.disconnected) {
      try {
        if (isMihomo) {
          await MihomoChannel.stop();
        } else {
          await VpnChannel.stop();
        }
      } catch (_) {
        // The old service may already be gone; switching still proceeds.
      }
    }
    status = VpnStatus.disconnected;
    error = null;
    connectedAt = null;
    exitDetail = null;
    upSpeed = downSpeed = totalUp = totalDown = 0;
    needsReconnect = false;
    _trafficTimer?.cancel();
    write('device.engine', value);
    notifyListeners();
  }

  /// Replaces the Mihomo subscription list (stored encrypted).
  Future<void> saveMihomoSubscriptions(List<MihomoSubscription> items) async {
    mihomoSubscriptions = List.unmodifiable(items);
    notifyListeners();
    try {
      await _secrets.write(
        key: _kMihomoSubs,
        value: MihomoSubscription.encodeList(mihomoSubscriptions),
      );
    } catch (e) {
      error = 'Mihomo subscriptions could not be saved: $e';
      notifyListeners();
    }
  }

  /// Replaces the Mihomo routes and keeps the next connection in step.
  Future<void> saveMihomoRoutes(MihomoRoutes value) async {
    mihomoRoutes = value;
    await _prefs.setString(_kMihomoRoutes, value.encode());
    if (isConnected && isMihomo) needsReconnect = true;
    notifyListeners();
  }

  /// Downloads the usage and expiry of every Mihomo subscription that can
  /// report them. A failure keeps the last numbers and says why.
  Future<void> refreshMihomoProviderInfo() async {
    if (mihomoSubscriptions.isEmpty) return;
    final next = Map<String, MihomoProviderInfo>.of(mihomoProviderInfo);
    var changed = false;
    await Future.wait([
      for (final item in mihomoSubscriptions)
        MihomoController.subscriptionInfo(item.url).then((info) {
          if (info.ok) {
            next[item.url] = info;
            changed = true;
          } else {
            next[item.url] = MihomoProviderInfo(
              upload: next[item.url]?.upload ?? 0,
              download: next[item.url]?.download ?? 0,
              total: next[item.url]?.total ?? 0,
              expire: next[item.url]?.expire ?? 0,
              error: info.error,
            );
            changed = true;
          }
        }),
    ]);
    if (!changed) return;
    mihomoProviderInfo = Map.unmodifiable(next);
    await _prefs.setString(
      _kMihomoProviderInfo,
      MihomoProviderInfo.encodeMap(mihomoProviderInfo),
    );
    notifyListeners();
  }

  void setThemeColor(ThemeColor value) =>
      write('device.theme.color', value.name);

  void setThemeMode(ThemeMode value) => write('device.theme.mode', value.name);

  void setFontFamily(String value) {
    if (!const {'OpenSans', 'JetBrainsMono', 'system'}.contains(value)) return;
    write('device.theme.font', value);
  }

  void setFontScale(double value) =>
      write('device.theme.fontScale', value.clamp(0.9, 1.3));

  void setMotionEnabled(bool value) => write('device.ui.motion', value);

  void setPageTransition(String value) {
    if (!const {'fade', 'zoom', 'slide'}.contains(value)) return;
    write('device.ui.pageTransition', value);
  }

  void setTabTransition(String value) {
    if (!const {'fade', 'slide', 'scale', 'lift'}.contains(value)) return;
    write('device.ui.tabTransition', value);
  }

  void setMeshBackground(bool value) => write('device.ui.mesh', value);

  /// Restores the visual preferences without touching profiles, accounts or routing.
  void resetAppearance() {
    _setDevice(
      device
          .updated('theme.color', ThemeColor.neon.name)
          .updated('theme.mode', ThemeMode.dark.name)
          .updated('theme.font', 'OpenSans')
          .updated('theme.fontScale', 1.0)
          .updated('ui.motion', true)
          .updated('ui.pageTransition', 'fade')
          .updated('ui.tabTransition', 'slide')
          .updated('ui.mesh', true),
      reconnect: false,
    );
  }

  // endregion

  // region configs

  XrayConfigBuilder get builder => XrayConfigBuilder(
    profile,
    device,
    worker: worker,
    uuid: workerUuid,
    defaultPrivateDnsServers: defaultPrivateDnsServers,
  );

  /// Builds the config used for both display and connection startup.
  Future<XrayBuild> buildConfig() => builder.build(mode, variant: variant);

  // endregion

  // region init

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    await SystemProxy.recoverStale();
    final secureRandom = math.Random.secure();
    _mihomoControllerSecret = base64Url.encode(
      List<int>.generate(32, (_) => secureRandom.nextInt(256)),
    ).replaceAll('=', '');
    MihomoController.secret = _mihomoControllerSecret;
    _ready = true;
    _stored = Profile.fromJson(_decodeMap(_prefs.getString(_kProfile)))
        .updated('vless', null);
    device = DeviceSettings.fromJson(_decodeMap(_prefs.getString(_kDevice)));
    mihomoRoutes = MihomoRoutes.decode(_prefs.getString(_kMihomoRoutes));
    mihomoProviderInfo = MihomoProviderInfo.decodeMap(
      _prefs.getString(_kMihomoProviderInfo),
    );
    if (_prefs.containsKey('configOverrides')) {
      await _prefs.remove('configOverrides');
    }

    try {
      final accounts = await _secrets.read(key: _kSecretAccounts);
      if (accounts != null) {
        cfAccounts = (jsonDecode(accounts) as List)
            .whereType<Map>()
            .map((e) => SavedCfAccount.fromJson(Map<String, dynamic>.from(e)))
            .whereType<SavedCfAccount>()
            .toList();
      }
    } catch (_) {
      // Unreadable secrets (e.g. restored from another device): set up again.
    }
    try {
      mihomoSubscriptions = MihomoSubscription.decodeList(
        await _secrets.read(key: _kMihomoSubs),
      );
    } catch (_) {
      // A locked keystore must not block the rest of the app.
    }
    try {
      protonIdentity = ProtonIdentity.fromStored(
        await _secrets.read(key: _kProtonIdentity),
      );
      final profiles = await _secrets.read(key: _kProtonProfiles);
      if (profiles != null && profiles.isNotEmpty) {
        protonProfiles = (jsonDecode(profiles) as List)
            .whereType<Map>()
            .map((e) => ProtonProfile.fromJson(Map<String, dynamic>.from(e)))
            .where((p) => p.server.entryIp.isNotEmpty && p.server.peerPublicKey.isNotEmpty)
            .toList();
      }
      final expiry = await _secrets.read(key: _kProtonCertificate);
      final millis = int.tryParse(expiry ?? '');
      if (millis != null && millis > 0) {
        protonCertificateExpiry = DateTime.fromMillisecondsSinceEpoch(millis);
      }
    } catch (_) {
      // A locked keystore must not block the rest of the app.
    }
    _applyDeviceSideEffects();

    // The state events come from the Android VPN service; a desktop build has none.
    if (VpnChannel.isSupported) {
      _stateSub = VpnChannel.states.listen(_onVpnState);
      _mihomoStateSub = MihomoChannel.states.listen(
        _onMihomoState,
        onError: (_) {},
      );
    }
    CloudflareClient.tunnelPort = () => activeProxyPort;
    // A desktop core that stops on its own (a crash, a lost adapter) must not leave the
    // app showing protection that is gone.
    desktopTunnel.onUnexpectedExit = _onDesktopCoreExit;
    windowsTor.onUnexpectedExit = (reason) =>
        _onDesktopCoreExit('Tor: $reason');
    windowsMihomo.onUnexpectedExit = (reason) =>
        _onDesktopCoreExit('Mihomo: $reason');
    notifyListeners();
    _redeployDue();
    unawaited(refreshUsage());
    unawaited(refreshLanIp());
    _syncLanTimer();
  }

  static Map<String, dynamic> _decodeMap(String? raw) {
    if (raw == null) return {};
    try {
      final v = jsonDecode(raw);
      return v is Map ? Map<String, dynamic>.from(v) : {};
    } catch (_) {
      return {};
    }
  }

  @override
  void dispose() {
    // The desktop tunnel is stopped by [shutdownDesktop] before the window closes; doing the
    // async work here would run long after the widget tree is gone.
    desktopTunnel.stop();
    themeColor.dispose();
    themeMode.dispose();
    fontFamily.dispose();
    fontScale.dispose();
    motionEnabled.dispose();
    pageTransition.dispose();
    tabTransition.dispose();
    meshBackground.dispose();
    MihomoController.secret = null;
    _stateSub?.cancel();
    _mihomoStateSub?.cancel();
    _trafficTimer?.cancel();
    _stopMihomoQualityMonitor();
    _lanTimer?.cancel();
    super.dispose();
  }

  // endregion

  // region reading and writing settings

  /// A setting by path: "device.…" reads [device], anything else [profile]
  /// (e.g. "vless.ech.enabled", the selected deployment's).
  Object? read(String path) => path.startsWith('device.')
      ? readPath(device.toJson(), path.substring(7))
      : readPath(profile.toJson(), path);

  String readString(String path) => '${read(path) ?? ''}';

  bool readBool(String path) => read(path) == true;

  int readInt(String path) => (read(path) as num?)?.toInt() ?? 0;

  List<String> readList(String path) =>
      (read(path) as List? ?? const []).map((e) => '$e').toList();

  /// Sets a setting by path (see [read]). Empty strings mean "not set".
  void write(String path, Object? value) {
    if (value is String && value.trim().isEmpty) value = null;
    if (path.startsWith('device.')) {
      _setDevice(
        device.updated(path.substring(7), value),
        reconnect:
            !path.startsWith('device.theme.') &&
            !path.startsWith('device.ui.') &&
            !path.startsWith('device.dashboard.'),
      );
    } else if (path.startsWith('vless.')) {
      _setVless(
        VlessSettings.parse(
          writePath(vless.toJson(), path.substring(6), value),
        ),
      );
    } else {
      _setProfile(profile.updated(path, value));
    }
  }

  /// Stores [value]; its VLESS part goes to the selected deployment.
  void _setProfile(Profile value) {
    _stored = value.updated('vless', null);
    _profile = null;
    _prefs.setString(_kProfile, jsonEncode(_stored.toSparseJson()));
    _markChangedWhileConnected();
    if (jsonEncode(value.vless.toJson()) != jsonEncode(vless.toJson())) {
      _setVless(value.vless);
    }
    notifyListeners();
  }

  /// Saves the selected deployment's VLESS settings. A new proxy IPs list or fallback website
  /// (its ENV) is deployed right away.
  void _setVless(VlessSettings value) {
    final s = selected;
    if (s == null) return;
    final old = s.deployment.vless;
    final envChanged =
        jsonEncode(old.proxyIps) != jsonEncode(value.proxyIps) ||
        old.fallbackUrl != value.fallbackUrl;
    // Placement is part of the script upload's metadata, so a change needs a redeploy too.
    final scriptChanged =
        envChanged ||
        old.placement != value.placement ||
        old.placementRegion != value.placementRegion;
    _putDeployment(
      s.account,
      s.deployment.copyWith(vless: value, pending: scriptChanged ? true : null),
    );
    _markChangedWhileConnected();
    notifyListeners();
    if (scriptChanged) unawaited(redeploy(s.account, s.deployment.type));
  }

  void _setDevice(DeviceSettings value, {bool reconnect = true}) {
    device = value;
    _profile = null;
    _prefs.setString(_kDevice, jsonEncode(device.toSparseJson()));
    _applyDeviceSideEffects();
    if (reconnect) _markChangedWhileConnected();
    notifyListeners();
  }

  void _applyDeviceSideEffects() {
    _syncLanTimer();
    LocalProxy.credentials = device.lanAuth;
    themeColor.value = ThemeColor.fromName(device.themeColor);
    themeMode.value =
        ThemeMode.values.asNameMap()[device.themeMode] ?? ThemeMode.system;
    fontFamily.value = device.fontFamily;
    fontScale.value = device.fontScale;
    motionEnabled.value = device.motionEnabled;
    pageTransition.value = device.pageTransition;
    tabTransition.value = device.tabTransition;
    meshBackground.value = device.meshBackground;
  }

  /// Defaults everywhere except the private parts and the configured clean IPs and endpoints.
  void resetSettings() {
    final current = profile;
    _setProfile(
      current
          .keepingPrivate(const Profile())
          .updated('vless.cleanIps', current.vless.cleanIps)
          .updated('warp.endpoints', current.warp.endpoints)
          .updated('masque.endpoints', current.masque.endpoints),
    );
  }

  void _markChangedWhileConnected() {
    if (status != VpnStatus.disconnected) needsReconnect = true;
  }

  // endregion

  // region settings file

  static const _settingsFileFormat = 'miliconfig-settings';

  /// A settings file to share: the profile (VLESS: the selected deployment's) without the
  /// private parts.
  String exportSettingsFile() => const JsonEncoder.withIndent('  ').convert({
    'format': _settingsFileFormat,
    'exportedAt': DateTime.now().toUtc().toIso8601String(),
    'profile': profile.toExportJson(),
  });

  /// Applies a file from [exportSettingsFile] (its VLESS settings to the selected deployment);
  /// the private parts and device settings stay. Throws [FormatException] if [text] isn't a
  /// settings file.
  void importSettingsFile(String text) {
    final Object? data;
    try {
      data = jsonDecode(text);
    } on FormatException {
      throw const FormatException("This file isn't valid JSON.");
    }
    if (data is! Map ||
        data['format'] != _settingsFileFormat ||
        data['profile'] is! Map) {
      throw const FormatException("This isn't a MiliConfig settings file.");
    }
    final imported = Profile.fromJson(
      Map<String, dynamic>.from(data['profile'] as Map),
    );
    _setProfile(profile.keepingPrivate(imported));
  }

  // endregion

  // region VPN

  void _onVpnState(VpnStateEvent event) {
    if ((_activeEngine ?? engine) == 'mihomo') return;
    _applyConnectionState(
      event.status,
      event.error,
      event.connectedAt,
      event.detail,
    );
  }

  void _onMihomoState(MihomoStateEvent event) {
    if ((_activeEngine ?? engine) != 'mihomo') return;
    final next = switch (event.state) {
      'connected' => _mihomoInternetVerified ? VpnStatus.connected : VpnStatus.connecting,
      'connecting' => VpnStatus.connecting,
      'disconnecting' => VpnStatus.disconnecting,
      _ => VpnStatus.disconnected,
    };
    _applyConnectionState(
      next,
      event.error,
      event.connectedAt > 0
          ? DateTime.fromMillisecondsSinceEpoch(event.connectedAt)
          : null,
      event.remark,
    );
  }

  void _applyConnectionState(
    VpnStatus next,
    String? nextError,
    DateTime? nextConnectedAt,
    String? detail,
  ) {
    final wasConnected = status == VpnStatus.connected;
    final sameSession = connectedAt != null && connectedAt == nextConnectedAt;
    status = next;
    error = nextError;
    connectedAt = nextConnectedAt;
    exitDetail = detail;
    if (status == VpnStatus.connected) {
      _startTrafficTimer();
      if (!wasConnected && !sameSession) {
        needsReconnect = false;
        totalUp = totalDown = 0;
        unawaited(refreshMyIps());
        unawaited(refreshUsage());
        _redeployDue(); // The API may only be reachable through the tunnel.
      }
    } else {
      _trafficTimer?.cancel();
      upSpeed = downSpeed = 0;
      if (status == VpnStatus.disconnected) {
        pingMs = null;
        myIps = null;
        needsReconnect = false;
        if (!easyRunning) easyStage = EasyStage.idle;
      }
    }
    notifyListeners();
  }

  void _startTrafficTimer() {
    _trafficTimer?.cancel();
    _trafficBusy = false;
    _trafficTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (_trafficBusy) return;
      _trafficBusy = true;
      try {
        if (!VpnChannel.isSupported) {
          // A desktop build has no VPN service to count bytes: the machine's interfaces are
          // sampled instead, so the speed card shows real traffic instead of 0 B/s.
          final t = await DesktopNet.traffic();
          if (!isConnected) return;
          upSpeed = t.up;
          downSpeed = t.down;
          totalUp = t.totalUp;
          totalDown = t.totalDown;
        } else if (isMihomo) {
          final rate = await MihomoChannel.traffic();
          if (!isConnected) return;
          final total = await MihomoChannel.totalTraffic();
          if (!isConnected) return;
          upSpeed = rate.up;
          downSpeed = rate.down;
          totalUp = total.up;
          totalDown = total.down;
        } else {
          final t = await VpnChannel.traffic();
          if (!isConnected) return;
          upSpeed = t.up;
          downSpeed = t.down;
          totalUp = t.totalUp;
          totalDown = t.totalDown;
        }
        // The dashboard has its own 2s ticker. Avoid rebuilding the whole app (all tabs and
        // the shell) just to update two labels.
      } catch (_) {
        // Core stopping; ignore.
      } finally {
        _trafficBusy = false;
      }
    });
  }

  void _startMihomoQualityMonitor() {
    _stopMihomoQualityMonitor();
    mihomoQuality = null;
    _lastMihomoExitIp = null;
    mihomoConsecutiveQualityFailures = 0;
    _mihomoRecoveryBusy = false;
    _mihomoRecoveryAllowedAt = null;
    _mihomoRecoveryCount = 0;
    _mihomoQualityTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _measureMihomoQuality();
    });
    // Let _applyConnectionState publish Connected before the first sample starts.
    Future<void>.delayed(const Duration(seconds: 1), _measureMihomoQuality);
  }

  void _stopMihomoQualityMonitor() {
    _mihomoQualityGeneration++;
    _mihomoQualityTimer?.cancel();
    _mihomoQualityTimer = null;
    _mihomoQualityBusy = false;
    mihomoQuality = null;
    _lastMihomoExitIp = null;
    mihomoConsecutiveQualityFailures = 0;
    _mihomoRecoveryBusy = false;
    _mihomoRecoveryAllowedAt = null;
    _mihomoRecoveryCount = 0;
  }

  Future<void> _measureMihomoQuality() async {
    if (_mihomoQualityBusy || !isConnected || !isMihomo) return;
    _mihomoQualityBusy = true;
    final generation = _mihomoQualityGeneration;
    try {
      final sample = await MihomoQualityMonitor.measure(
        previousExitIp: _lastMihomoExitIp,
      );
      if (!isConnected || !isMihomo || generation != _mihomoQualityGeneration) return;
      mihomoQuality = sample;
      if (sample.exitIp != null) _lastMihomoExitIp = sample.exitIp;
      if (sample.degraded) {
        mihomoConsecutiveQualityFailures++;
      } else {
        mihomoConsecutiveQualityFailures = 0;
        _mihomoRecoveryCount = 0;
        _mihomoRecoveryAllowedAt = null;
      }
      notifyListeners();
      if (mihomoConsecutiveQualityFailures >=
          MihomoSelfHealPolicy.failureThreshold) {
        await _attemptMihomoRecovery();
      }
    } catch (_) {
      // Quality telemetry must never interrupt an otherwise active VPN session.
    } finally {
      if (generation == _mihomoQualityGeneration) {
        _mihomoQualityBusy = false;
      }
    }
  }

  /// Tries a small number of known-good alternate exits after repeated end-to-end
  /// failures. Recovery is rate-limited and never tears down the whole VPN merely
  /// because a health probe failed.
  Future<void> _attemptMihomoRecovery() async {
    if (_mihomoRecoveryBusy || !isConnected || !isMihomo) return;
    final now = DateTime.now();
    final allowedAt = _mihomoRecoveryAllowedAt;
    if (allowedAt != null && now.isBefore(allowedAt)) return;
    _mihomoRecoveryBusy = true;
    final generation = _mihomoQualityGeneration;
    String? originalSelection;
    var recovered = false;
    try {
      final before = await MihomoController.groups();
      final global = before.where((g) => g.name == 'MILI').firstOrNull;
      if (global == null) return;
      originalSelection = global.now;
      final tested = await MihomoController.testGroup('MILI');
      final refreshed = tested.where((g) => g.name == 'MILI').firstOrNull;
      if (refreshed == null) return;
      final alternatives = MihomoSelfHealPolicy.alternatives(
        refreshed,
        current: originalSelection,
      );
      final attempts = alternatives.take(MihomoSelfHealPolicy.maxSwitchAttempts);
      for (final candidate in attempts) {
        if (generation != _mihomoQualityGeneration || !isConnected || !isMihomo) return;
        final selected = await MihomoController.select('MILI', candidate.name);
        if (!selected) continue;
        await Future<void>.delayed(const Duration(seconds: 2));
        if (generation != _mihomoQualityGeneration || !isConnected || !isMihomo) return;
        final probe = await MihomoConnectivityProbe.run(
          timeout: const Duration(seconds: 10),
        );
        if (probe.ok) {
          recovered = true;
          mihomoConsecutiveQualityFailures = 0;
          _mihomoRecoveryCount = 0;
          _mihomoRecoveryAllowedAt = null;
          _lastMihomoExitIp = null;
          exitDetail = 'Connection recovered automatically using ${candidate.name}.';
          notifyListeners();
          break;
        }
      }
      if (!recovered && generation == _mihomoQualityGeneration &&
          isConnected && isMihomo) {
        // Avoid leaving the user on an unverified alternate if all candidates fail.
        if (originalSelection != null) {
          await MihomoController.select('MILI', originalSelection);
        }
        _mihomoRecoveryCount++;
        _mihomoRecoveryAllowedAt = DateTime.now().add(
          MihomoSelfHealPolicy.cooldown(_mihomoRecoveryCount - 1),
        );
        exitDetail = 'Connection quality is degraded. Automatic recovery found no verified alternate; VPN remains active.';
        notifyListeners();
      }
    } catch (_) {
      // A recovery attempt must not crash or silently disconnect the session.
    } finally {
      if (generation == _mihomoQualityGeneration) {
        _mihomoRecoveryBusy = false;
      }
    }
  }

  /// The main connect button: the chosen connection type, straight away. The smart
  /// engine is its own button ([easyConnect]).
  Future<void> toggle() =>
      status == VpnStatus.disconnected ? connect() : disconnect();

  Future<void> connect() async {
    if (isBusy) return;
    // Desktop builds run the tunnel themselves (see [_connectDesktop]).
    if (!VpnChannel.isSupported) return _connectDesktop();
    error = null;
    status = VpnStatus.connecting;
    notifyListeners();
    try {
      _activeEngine = engine;
      if (isMihomo) {
        _mihomoInternetVerified = false;
        // Android MihomoVpnService always establishes a TUN descriptor; unlike Xray
        // proxy-only mode, it therefore always requires Android VPN consent.
        if (!await VpnChannel.prepare(vpn: true)) {
          throw StateError('VPN permission denied');
        }
        if (mihomoSubscriptions.isEmpty) {
          throw StateError('Add a Mihomo subscription first');
        }
        await MihomoChannel.setup(
          MihomoConfigBuilder.build(mihomoSubscriptions, routes: mihomoRoutes),
        );
        await MihomoChannel.start(vpn: true, preparePermission: false);
        try {
          await MihomoController.verifyAndroidRouteReady();
          final internet = await MihomoConnectivityProbe.run();
          if (!internet.ok) {
            throw StateError(internet.message);
          }
          _mihomoInternetVerified = true;
          _startMihomoQualityMonitor();
          _applyConnectionState(
            VpnStatus.connected,
            null,
            DateTime.now(),
            'Mihomo: node selected; HTTPS download and upload verified.',
          );
        } catch (_) {
          // Do not leave a live TUN behind when the selected node cannot carry
          // real app-process HTTPS traffic in both directions.
          _mihomoInternetVerified = false;
          _stopMihomoQualityMonitor();
          try { await MihomoChannel.stop(); } catch (_) {}
          rethrow;
        }
        return;
      }
      if (!await VpnChannel.prepare(vpn: !proxyMode)) {
        throw StateError('VPN permission denied');
      }
      // First WARP / MASQUE connection: register the account, which also gives its endpoints.
      final warp = profile.warp, masque = profile.masque;
      if (mode.isWarp && (warp.account == null || warp.endpoints.isEmpty)) {
        await renewWarpAccount();
      }
      if (mode == ConnectionMode.masque &&
          (masque.account == null || masque.endpoints.isEmpty)) {
        await renewMasqueAccount();
      }
      if (mode == ConnectionMode.serverless &&
          serverlessMode == ServerlessMode.domainFronting &&
          !await VpnChannel.mitmCaExists()) {
        throw StateError(
          'Install the MITM certificate first: Settings → Serverless.',
        );
      }
      await _start();
    } catch (e) {
      _activeEngine = null;
      _mihomoInternetVerified = false;
      _stopMihomoQualityMonitor();
      status = VpnStatus.disconnected;
      error = e is StateError ? e.message : '$e';
      notifyListeners();
    }
  }

  Future<void> disconnect() async {
    if (!VpnChannel.isSupported) return _disconnectDesktop();
    try {
      final activeEngine = _activeEngine ?? engine;
      await (activeEngine == 'mihomo' ? MihomoChannel.stop() : VpnChannel.stop());
    } catch (_) {
      // The core may already be gone; the UI must not stay "connected".
    } finally {
      status = VpnStatus.disconnected;
      error = null;
      connectedAt = null;
      needsReconnect = false;
      _activeEngine = null;
      _mihomoInternetVerified = false;
      _stopMihomoQualityMonitor();
      _trafficTimer?.cancel();
      notifyListeners();
    }
  }

  /// Desktop: starts the bundled Xray core with the same config the Android build makes. In VPN
  /// mode the core creates its own TUN interface and takes over the system's routing table, so
  /// every program is tunneled; where that is not permitted the core falls back to its mixed
  /// inbound and the system proxy (127.0.0.1:10808) is pointed at it.
  Future<void> _connectDesktop() async {
    if (isBusy) return;
    _activeEngine = engine;
    error = null;
    exitDetail = null;
    status = VpnStatus.connecting;
    notifyListeners();
    try {
      // Request elevation only for whole-system Windows mode, never during app startup.
      if (Platform.isWindows && !proxyMode) {
        final shouldContinue = await continueAfterElevation();
        if (!shouldContinue) exit(0);
      }
      // Mihomo is its own core on every platform: on Windows it owns a TUN adapter the
      // way NekoBox and Throne run it, instead of Xray's.
      if (isMihomo) return await _connectDesktopMihomo();
      if (mode == ConnectionMode.psiphon) {
        throw StateError(
          'Psiphon has no official Windows build. Use Tor, VLESS, WARP, MASQUE or '
          'Mihomo on $platformLabel.',
        );
      }
      final torExit =
          mode == ConnectionMode.tor ||
          XrayConfigBuilder.exitFor(mode, device, profile.chains) ==
              ExitNode.tor;
      final build = await buildConfig();
      // Tor's own relay connections bypass the TUN through Xray's tor-in inbound; without
      // that rule a whole-system tunnel would route Tor back into itself.
      final config = torExit
          ? WindowsEngines.withTorUpstream(build.config)
          : build.config;
      // The address this machine has on its own: a tunnel that still leaves with it is
      // caught below instead of being shown as connected.
      directIpInfo ??= await fetchDirectIpInfo().timeout(
        const Duration(seconds: 8),
        onTimeout: () => null,
      );
      final failures = <String>[];
      // VPN mode first (the default); the proxy is both the fallback and the mode the user
      // picked. Each attempt has to prove it carries traffic before it is called connected:
      // a core that loads a config and opens its port says nothing about the exit working.
      for (final wholeSystem in <bool>[if (!proxyMode) true, false]) {
        final label = wholeSystem ? 'VPN mode' : 'proxy mode';
        try {
          await _startDesktopCore(
            config,
            wholeSystem: wholeSystem,
            torExit: torExit,
          );
          final check = await DesktopNet.verify(
            directIp: directIpInfo?.ip,
            timeout: Duration(seconds: torExit ? 30 : 12),
          );
          if (!check.ok) {
            throw DesktopTunnelException(
              check.reason ?? 'the tunnel did not carry any traffic',
            );
          }
          final note = desktopTunnel.mode == TunnelMode.wholeSystem
              ? desktopTunnel.note ??
                    'Whole-system tunnel: every program goes through the VPN.'
              : await SystemProxy.enable(DesktopTunnel.proxyPort);
          status = VpnStatus.connected;
          connectedAt = DateTime.now();
          exitDetail = failures.isEmpty
              ? note
              : '${failures.last} → $note';
          needsReconnect = false;
          notifyListeners();
          unawaited(DesktopNet.resetTraffic());
          unawaited(refreshMyIps());
          unawaited(refreshUsage());
          unawaited(testPing());
          return;
        } on WindowsEngineException catch (e) {
          failures.add('$label: ${e.message}');
          await _stopDesktopTunnel();
        } on DesktopTunnelException catch (e) {
          failures.add('$label: ${e.message}');
          await _stopDesktopTunnel();
        }
      }
      throw DesktopTunnelException(
        'Neither the VPN nor the proxy could carry traffic:\n'
        '${failures.join('\n')}',
      );
    } on WindowsEngineException catch (e) {
      await _stopDesktopTunnel();
      status = VpnStatus.disconnected;
      error = e.message;
      notifyListeners();
    } on DesktopTunnelException catch (e) {
      await _stopDesktopTunnel();
      status = VpnStatus.disconnected;
      error = e.message;
      notifyListeners();
    } catch (e) {
      await _stopDesktopTunnel();
      _activeEngine = null;
      status = VpnStatus.disconnected;
      error = e is StateError ? e.message : '$e';
      notifyListeners();
    }
  }

  /// Starts the desktop core for one capture mode, with Tor when it is the exit, and leaves
  /// the system proxy in the state that mode needs.
  Future<void> _startDesktopCore(
    Map<String, dynamic> config, {
    required bool wholeSystem,
    required bool torExit,
  }) async {
    await desktopTunnel.start(config, wholeSystem: wholeSystem);
    if (wholeSystem) {
      // A proxy left over from an earlier session would double up on the tunnel.
      await SystemProxy.disable();
    }
    if (torExit) {
      // After the core: Tor's bridges leave through its relay inbound, which only exists
      // once the core runs.
      await windowsTor.start(
        bridgeOption: device.torBridge,
        customBridges: profile.tor.bridges,
        builtInBridges: await _desktopTorBridges(),
        region: device.exitRegion,
      );
    }
  }

  /// Desktop Mihomo: the core owns the adapter when Windows allows it, and falls back to
  /// its mixed port plus the system proxy when it does not (a standard account, a missing
  /// driver), so a subscription always connects instead of failing.
  Future<void> _connectDesktopMihomo() async {
    if (mihomoSubscriptions.isEmpty) {
      throw StateError('Add a Mihomo subscription first');
    }
    final failures = <String>[];
    for (final wholeSystem in <bool>[if (!proxyMode) true, false]) {
      final label = wholeSystem ? 'Mihomo TUN' : 'Mihomo proxy';
      try {
        await windowsMihomo.start(
          MihomoConfigBuilder.build(
            mihomoSubscriptions,
            routes: mihomoRoutes,
            desktopTun: wholeSystem,
            desktopController: true,
            controllerSecret: _mihomoControllerSecret,
          ),
          wholeSystem: wholeSystem,
          wintun: wholeSystem
              ? DesktopTunnel.wintunBesideBundledCore()
              : null,
        );
        // Its port answers as soon as the config loads; only a request through it proves
        // the subscription's own node works.
        final check = await DesktopNet.verify(
          port: WindowsEngines.mihomoMixedPort,
        );
        if (!check.ok) {
          throw WindowsEngineException(
            check.reason ?? 'the subscription carried no traffic',
          );
        }
        final sysProxy = wholeSystem
            ? null
            : await SystemProxy.enable(WindowsEngines.mihomoMixedPort);
        desktopTunnel.attachExternal(
          wholeSystem: wholeSystem,
          note: wholeSystem
              ? 'Mihomo TUN: every program goes through the subscription.'
              : [
                  'Mihomo proxy on 127.0.0.1:${WindowsEngines.mihomoMixedPort}',
                  if (failures.isNotEmpty) '(${failures.last})',
                ].join(' '),
        );
        status = VpnStatus.connected;
        connectedAt = DateTime.now();
        exitDetail = [desktopTunnel.note, ?sysProxy].nonNulls.join(' ');
        needsReconnect = false;
        notifyListeners();
        unawaited(DesktopNet.resetTraffic());
        unawaited(refreshUsage());
        unawaited(testPing());
        return;
      } on WindowsEngineException catch (e) {
        failures.add('$label: ${e.message}');
        await windowsMihomo.stop();
        desktopTunnel.detachExternal();
      }
    }
    throw WindowsEngineException(
      'Mihomo connected neither as a TUN nor as a proxy:\n${failures.join('\n')}',
    );
  }

  /// Tor Project's bundled bridges, grouped by transport, for the Windows Tor process.
  Future<Map<String, List<String>>> _desktopTorBridges() async {
    try {
      final raw = await rootBundle.loadString('assets/tor/bridges.json');
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final lines = decoded['bridges'];
      if (lines is! List) return const {};
      return TorConfig.groupBridges(lines.whereType<String>());
    } catch (_) {
      // A build without the fetched bridges still has direct Tor and custom bridges.
      return const {};
    }
  }

  /// The desktop core stopped by itself: put the machine back on its own settings and
  /// offer a reconnect, instead of leaving the dashboard saying "Connected".
  void _onDesktopCoreExit(String reason) {
    if (!isDesktopPlatform) return;
    if (status == VpnStatus.disconnected) return;
    _activeEngine = null;
    status = VpnStatus.disconnected;
    connectedAt = null;
    upSpeed = downSpeed = totalUp = totalDown = 0;
    pingMs = null;
    needsReconnect = true;
    error = 'The tunnel core stopped unexpectedly: $reason';
    unawaited(windowsTor.stop());
    unawaited(windowsMihomo.stop());
    unawaited(SystemProxy.disable());
    notifyListeners();
  }

  Future<void> _disconnectDesktop() async {
    final active =
        status != VpnStatus.disconnected ||
        desktopTunnel.isRunning ||
        windowsTor.isRunning ||
        windowsMihomo.isRunning;
    await _stopDesktopTunnel();
    _activeEngine = null;
    if (!active) return;
    status = VpnStatus.disconnected;
    connectedAt = null;
    exitDetail = null;
    upSpeed = downSpeed = totalUp = totalDown = 0;
    pingMs = null;
    needsReconnect = false;
    unawaited(DesktopNet.resetTraffic());
    notifyListeners();
  }

  /// Stops every engine and restores the system proxy without touching [status], so a
  /// failed start can reset it itself.
  Future<void> _stopDesktopTunnel() async {
    try { await windowsMihomo.stop(); } catch (_) {}
    try { await windowsTor.stop(); } catch (_) {}
    try { await desktopTunnel.stop(); } catch (_) {}
    desktopTunnel.detachExternal();
    try { await SystemProxy.disable(); } catch (_) {}
  }

  /// Called when the desktop window closes: a tunnel (or a system proxy) must never outlive
  /// the app.
  Future<void> shutdownDesktop() async {
    if (isDesktopPlatform) await _disconnectDesktop();
  }

  Future<void> reconnect() async {
    if (!VpnChannel.isSupported) {
      // A reconnect must replace the engines too, not stack a second Tor on the old one.
      await windowsTor.stop();
      await windowsMihomo.stop();
      desktopTunnel.detachExternal();
      if (status == VpnStatus.disconnected) return _connectDesktop();
      needsReconnect = false;
      await desktopTunnel.stop();
      return _connectDesktop();
    }
    if (isMihomo) return connect();
    if (status == VpnStatus.disconnected) return connect();
    // Starting again replaces the running session in the service.
    needsReconnect = false;
    // Switching from Proxy to VPN mode needs the VPN permission.
    if (!await VpnChannel.prepare(vpn: !proxyMode)) {
      error = 'VPN permission denied';
      notifyListeners();
      return;
    }
    try {
      await _start();
    } catch (e) {
      error = e is StateError ? e.message : '$e';
      notifyListeners();
    }
  }

  Future<void> _start() async {
    final build = await buildConfig();
    // The Psiphon / Tor types connect directly. As an exit, Psiphon / Tor run only when the
    // config has their upstream inbound.
    final exitType = switch (mode) {
      ConnectionMode.psiphon => ExitNode.psiphon,
      ConnectionMode.tor => ExitNode.tor,
      _ => null,
    };
    final inbounds = (build.config['inbounds'] as List?) ?? const [];
    bool hasInbound(String tag) =>
        inbounds.any((i) => i is Map && i['tag'] == tag);
    final dnsMode =
        mode == ConnectionMode.serverless &&
        serverlessMode == ServerlessMode.dns;
    // The exit process: "psiphon" or "tor".
    final exit = dnsMode
        ? null
        : exitType?.name ??
              const [
                'psiphon',
                'tor',
              ].where((name) => hasInbound('$name-in')).firstOrNull;
    // The Psiphon / Tor types are already named after their exit.
    final exitInRemark = exit != null && exitType == null;
    await VpnChannel.start(
      config: build.config,
      // Shown after the app name in the notification header: "MiliConfig · Fragment · Psiphon".
      remark: [
        mode.label,
        if (exitInRemark)
          XrayConfigBuilder.exitLabel(ExitNode.values.byName(exit)),
        if (proxyMode) 'Proxy',
      ].join(' · '),
      perAppMode: device.perAppMode.name,
      apps: device.perAppApps,
      mtu: device.mtu,
      appendHttpProxy: device.appendHttpProxy,
      proxyOnly: proxyMode,
      exit: exit,
      exitDirect: exitType != null,
      exitRegion: dnsMode ? '' : device.exitRegion,
      torBridge: mode == ConnectionMode.tor ? device.torBridge : null,
      torCustomBridges: profile.tor.bridges,
      psiphonConfig: exit == 'psiphon'
          ? XrayConfigBuilder.psiphonConfigFor(mode, device)
          : null,
      browserDialer:
          mode == ConnectionMode.worker &&
          variant == ConnectionVariant.browserDialer,
      verifyConnection: mode.verifiesConnection,
    );
  }

  bool renewingWarp = false;

  /// Registers a fresh WARP account.
  Future<void> renewWarpAccount() async {
    if (renewingWarp) return;
    renewingWarp = true;
    notifyListeners();
    try {
      final reg = await const WarpRegistrar().register();
      write('warp.account', reg.account.toJson());
      // Its endpoints: the v4 / v6 addresses Cloudflare offered, on each port (Best Ping picks).
      write('warp.endpoints', reg.endpoints);
    } on WarpException catch (e) {
      throw e.network ? NetworkStateError(e.message) : StateError(e.message);
    } finally {
      renewingWarp = false;
      notifyListeners();
    }
  }

  bool renewingMasque = false;

  /// Registers a fresh WARP account enrolled for MASQUE, like [renewWarpAccount].
  Future<void> renewMasqueAccount() async {
    if (renewingMasque) return;
    renewingMasque = true;
    notifyListeners();
    try {
      final reg = await const MasqueRegistrar().register();
      write('masque.account', reg.account.toJson());
      write('masque.endpoints', reg.endpoints);
    } on MasqueException catch (e) {
      throw e.network ? NetworkStateError(e.message) : StateError(e.message);
    } finally {
      renewingMasque = false;
      notifyListeners();
    }
  }

  /// Checks GitHub for a newer release: through the tunnel when connected (release downloads
  /// may be slow or blocked otherwise). Null when this is the latest.
  Future<AppUpdate?> checkForUpdate({bool silent = false}) async {
    if (checkingUpdate) return availableUpdate;
    checkingUpdate = true;
    updateError = null;
    notifyListeners();
    final client = proxiedClient(activeProxyPort);
    try {
      // Desktop builds know their version at compile time and look for their own archive.
      final android = VpnChannel.isSupported;
      final info = android
          ? await VpnChannel.appInfo()
          : (version: kAppVersion, abis: const <String>[]);
      final update = await UpdateChecker(client).check(
        installed: info.version,
        abis: info.abis,
        desktopAssetSuffix: android ? null : desktopReleaseSuffix,
      );
      availableUpdate = update;
      return update;
    } on UpdateException catch (e) {
      updateError = e.message;
      if (!silent) throw StateError(e.message);
      return null;
    } on PlatformException catch (e) {
      updateError = e.message ?? 'Update check failed';
      if (!silent) throw StateError(updateError!);
      return null;
    } finally {
      checkingUpdate = false;
      client.close();
      notifyListeners();
    }
  }

  /// Downloads the available APK through the tunnel (when connected) and hands it to Android's
  /// package installer. Throws [StateError] with a user-facing message on failure.
  Future<void> installUpdate() async {
    final update = availableUpdate;
    if (update == null || downloadingUpdate) return;
    if (!VpnChannel.isSupported) {
      // A desktop build can't hand a package to an installer: save the archive into
      // Downloads and show it in the file manager.
      final url = update.desktopUrl;
      if (url == null || url.isEmpty) {
        throw StateError('This release has no $platformLabel build.');
      }
      downloadingUpdate = true;
      updateProgress = 0;
      updateError = null;
      notifyListeners();
      final client = proxiedClient(null);
      try {
        var lastNotified = -1.0;
        final file = await DesktopUpdater(client).download(
          url: url,
          fileName: update.desktopName ?? url.split('/').last,
          onProgress: (fraction) {
            updateProgress = fraction;
            if (fraction - lastNotified >= 0.01 || fraction >= 1) {
              lastNotified = fraction;
              notifyListeners();
            }
          },
        );
        await revealDownload(file);
        availableUpdate = null;
      } on DesktopUpdateException catch (e) {
        updateError = e.message;
        throw StateError(e.message);
      } finally {
        downloadingUpdate = false;
        client.close();
        notifyListeners();
      }
      return;
    }
    if (update.apkUrl == null || update.apkUrl!.isEmpty) {
      throw StateError('This release has no APK for this phone.');
    }
    downloadingUpdate = true;
    updateProgress = 0;
    updateError = null;
    notifyListeners();
    final client = proxiedClient(activeProxyPort);
    try {
      var lastNotified = -1.0;
      final file = await UpdateInstaller(client).download(
        update,
        onProgress: (fraction, _, __) {
          updateProgress = fraction;
          if (fraction - lastNotified >= 0.01 || fraction >= 1) {
            lastNotified = fraction;
            notifyListeners();
          }
        },
      );
      // Hand the update straight to the package installer. Existing installs are
      // upgrades of the same signed package, so Android applies its normal update flow.
      final started = await VpnChannel.installApk(file.path);
      if (!started) {
        throw StateError("Android couldn't open the package installer.");
      }
      // The installer took over; don't keep showing the banner if the user returns.
      availableUpdate = null;
    } on UpdateException catch (e) {
      updateError = e.message;
      throw StateError(e.message);
    } on PlatformException catch (e) {
      updateError = e.message ?? "Android couldn't install the update.";
      throw StateError(updateError!);
    } finally {
      downloadingUpdate = false;
      client.close();
      notifyListeners();
    }
  }

  /// Replaces Xray's geo files with the latest Iran-v2ray-rules release's, through the tunnel
  /// when connected (like [checkForUpdate]). A running connection uses them once it reconnects.
  Future<void> updateGeoAssets() async {
    final client = proxiedClient(activeProxyPort);
    try {
      await VpnChannel.saveGeoAssets(
        await GeoAssetsDownloader(client).download(),
      );
    } on GeoAssetsException catch (e) {
      throw StateError(e.message);
    } on PlatformException catch (e) {
      throw StateError(e.message ?? "Couldn't save the geo assets");
    } finally {
      client.close();
    }
  }

  /// Gets bridges of [transports] from Tor Project (Moat). Goes through the tunnel when
  /// connected, since bridges.torproject.org is often filtered.
  Future<List<String>> fetchTorBridges(List<String> transports) async {
    try {
      return await TorBridgeFetcher(
        proxyPort: activeProxyPort,
      ).fetch(transports);
    } on TorBridgesException catch (e) {
      throw StateError(
        isConnected
            ? e.message
            : '${e.message}. Connect first, then try again.',
      );
    }
  }

  /// Adds [lines] to the custom bridges, skipping ones already there; returns how many were added.
  int installTorBridges(List<String> lines) {
    final current = profile.tor.bridges;
    final added = lines.where((l) => !current.contains(l)).toSet().toList();
    if (added.isNotEmpty) write('tor.bridges', [...current, ...added]);
    return added.length;
  }

  /// Adds scan results to the selected protocol's existing endpoint setting.
  int installScannedIPs(List<String> ips, {required String protocol, required int port}) {
    final path = switch (protocol) {
      'vless' => 'vless.cleanIps',
      'warp' => 'warp.endpoints',
      'masque' => 'masque.endpoints',
      _ => throw ArgumentError.value(protocol, 'protocol'),
    };
    final current = readList(path);
    final values = ips.map((ip) {
      if (protocol == 'vless') return ip;
      return ip.contains(':') ? '[$ip]:$port' : '$ip:$port';
    });
    final added = values.where((value) => !current.contains(value)).toSet().toList();
    if (added.isNotEmpty) write(path, [...current, ...added]);
    return added.length;
  }

  Future<void> testPing() async {
    if (pinging) return;
    // Android needs a running tunnel for its delay; a desktop build can also measure the
    // node itself, which is what the button next to the node is asked for before connecting.
    if (!isDesktopPlatform && !isConnected) return;
    pinging = true;
    notifyListeners();
    try {
      if (isDesktopPlatform) {
        final measured = isConnected
            ? await DesktopNet.delay(
                port: isMihomo
                    ? WindowsEngines.mihomoMixedPort
                    : (activeProxyPort ?? LocalProxy.port),
              )
            : await _desktopNodeDelay();
        pingMs = measured ?? -1;
      } else {
        pingMs = await VpnChannel.measureDelay();
      }
    } catch (_) {
      pingMs = -1;
    }
    pinging = false;
    notifyListeners();
  }

  /// TCP latency to the selected exit's own endpoint (a node's server, the worker's host or
  /// a WARP endpoint), measured here instead of through the Android channel.
  Future<int?> _desktopNodeDelay() async {
    final chain = exitChain;
    if (chain != null) {
      final address = _splitEndpoint(_chainEndpoint(chain.link));
      if (address != null) return _tcpProbe(address.host, address.port);
    }
    final host = worker?.customDomain ?? worker?.host;
    if (host != null) return _tcpProbe(host, 443);
    final warp = _splitEndpoint(profile.warp.endpoints.firstOrNull ?? '');
    if (warp != null) return _tcpProbe(warp.host, warp.port);
    final masque = _splitEndpoint(profile.masque.endpoints.firstOrNull ?? '');
    if (masque != null) return _tcpProbe(masque.host, masque.port);
    return null;
  }

  /// Looks up the exit IPs through the tunnel (panel's "My IP").
  Future<void> refreshMyIps() async {
    if (!isConnected || loadingIps) return;
    loadingIps = true;
    notifyListeners();
    try {
      myIps = await fetchMyIps(proxyPort: activeProxyPort ?? LocalProxy.port);
    } finally {
      loadingIps = false;
      if (!isConnected) myIps = null;
      notifyListeners();
    }
  }

  /// The LAN address can change (Wi-Fi switch, hotspot on/off), so it's re-checked often.
  void _syncLanTimer() {
    if (device.lanSharing) {
      _lanTimer ??= Timer.periodic(
        const Duration(seconds: 5),
        (_) => refreshLanIp(),
      );
    } else {
      _lanTimer?.cancel();
      _lanTimer = null;
    }
  }

  Future<void> refreshLanIp() async {
    final ip = await lanIPv4();
    if (ip == lanIp) return;
    lanIp = ip;
    notifyListeners();
  }

  // endregion

  // region Proton VPN

  bool get hasProtonProfiles => protonProfiles.isNotEmpty;

  /// The certificate is still valid, so stored or bundled endpoints can be used.
  bool get protonCertificateValid =>
      protonCertificateExpiry != null &&
      protonCertificateExpiry!.isAfter(DateTime.now());

  /// Builds the identity, registers it and ranks the free endpoints.
  ///
  /// With [force] it runs again even when profiles already exist (the UI's
  /// refresh button). When the API cannot be reached but a valid certificate is
  /// stored, the bundled public node list is used instead — the key is already
  /// registered, so those endpoints are usable.
  Future<void> prepareProtonProfiles({bool force = false}) async {
    if (protonGenerating) return;
    if (!force && protonProfiles.isNotEmpty && protonCertificateValid) return;
    protonGenerating = true;
    protonError = null;
    protonUsingBundled = false;
    protonStage = ProtonStage.session;
    notifyListeners();
    protonIdentity ??= ProtonIdentity.generate();
    // Keep the identity even when this run fails later: the key may already be
    // registered, and a fresh seed would need a second registration.
    try {
      await _secrets.write(
        key: _kProtonIdentity,
        value: protonIdentity!.seedBase64,
      );
    } catch (_) {
      // A locked keystore is reported by the save at the end of a run.
    }
    final client = proxiedClient(activeProxyPort);
    try {
      final generation = await generateProtonProfiles(
        identity: protonIdentity!,
        client: client,
        onStage: (stage) {
          protonStage = stage;
          notifyListeners();
        },
      );
      protonProfiles = generation.profiles;
      protonCertificateExpiry = generation.certificateExpiry;
      await _saveProton();
    } on ProtonException catch (e) {
      protonError = e.message;
      // The certificate only covers Proton's own API bookkeeping: a WireGuard
      // handshake needs this install's key and the server's public key, so the
      // bundled endpoints stay usable even when registration failed.
      final bundled = await _bundledProtonProfiles();
      if (bundled.isNotEmpty) {
        protonProfiles = bundled;
        protonUsingBundled = true;
      }
    } catch (e) {
      protonError = '$e';
    } finally {
      client.close();
      protonGenerating = false;
      protonStage = protonProfiles.isEmpty ? null : ProtonStage.done;
      notifyListeners();
    }
  }

  /// Uses [profile] as a standalone WireGuard node (Node mode): the only route
  /// that carries Proton's UDP without a worker in front of it.
  Future<void> useProtonProfile(ProtonProfile profile) async {
    final identity = protonIdentity ??= ProtonIdentity.generate();
    try {
      await _secrets.write(
        key: _kProtonIdentity,
        value: identity.seedBase64,
      );
    } catch (_) {
      // A locked keystore only costs a new key on the next run.
    }
    final chain = profile.toChain(identity);
    // Replace earlier Proton chains so the list does not grow on every pick.
    final kept = this.profile.chains
        .where((c) => !c.name.startsWith('Proton · '))
        .map((c) => c.toJson())
        .toList();
    write('chains', [...kept, chain.toJson()]);
    write('device.exit.chains.node', chain.id);
    setMode(ConnectionMode.node);
    notifyListeners();
  }

  /// Uses one of the public Proton locations as the Node-mode exit, without
  /// waiting for the certificate: the directory already carries the hostname
  /// and the server's WireGuard public key.
  Future<void> useProtonNode({
    required String name,
    required String country,
    required String city,
    required String host,
    required String peerPublicKey,
    int port = protonDefaultPort,
  }) => useProtonProfile(
    ProtonProfile(
      server: ProtonServer(
        name: name,
        country: country,
        city: city,
        entryIp: host,
        peerPublicKey: peerPublicKey,
      ),
      port: port,
    ),
  );

  Future<void> _saveProton() async {
    try {
      if (protonIdentity != null) {
        await _secrets.write(
          key: _kProtonIdentity,
          value: protonIdentity!.seedBase64,
        );
      }
      await _secrets.write(
        key: _kProtonProfiles,
        value: jsonEncode([for (final p in protonProfiles) p.toJson()]),
      );
      if (protonCertificateExpiry != null) {
        await _secrets.write(
          key: _kProtonCertificate,
          value: '${protonCertificateExpiry!.millisecondsSinceEpoch}',
        );
      }
    } catch (e) {
      error = 'Proton profiles could not be saved: $e';
    }
  }

  Future<List<ProtonProfile>> _bundledProtonProfiles() async {
    try {
      final raw = await rootBundle.loadString(protonBundledNodesAsset);
      final servers = parseProtonBundledNodes(raw);
      return [
        for (final server in servers.take(20))
          ProtonProfile(server: server, port: protonDefaultPort),
      ];
    } catch (_) {
      return const [];
    }
  }

  // endregion

  // region smart connect

  /// Routes tried recently that failed, and routes that already produced a
  /// verified exit, so the engine learns from this session.
  final Map<String, int> _easyFailures = {};
  final Set<String> _easyVerified = {};

  void _setEasyStage(EasyStage stage, [String detail = '']) {
    easyStage = stage;
    easyDetail = detail;
    notifyListeners();
  }

  /// Smart connect: the user only presses the button.
  ///
  /// It checks the network, auto-scans clean IPs when the worker has none,
  /// measures every usable route, connects to the best one, and verifies that
  /// the real exit IP changed. A route that fails or does not change the exit is
  /// replaced by the next one, and every step is reported through [easyStage].
  Future<void> easyConnect() async {
    if (easyRunning || isBusy) return;
    if (!VpnChannel.isSupported) return _easyConnectDesktop();
    if (isConnected) {
      await disconnect();
      return;
    }
    easyRunning = true;
    easyChoice = null;
    error = null;
    notifyListeners();
    try {
      _setEasyStage(EasyStage.checkingNetwork);
      // Let the frame with the first stage paint before the network work.
      await Future<void>.delayed(Duration.zero);
      directIpInfo = await fetchDirectIpInfo().timeout(
        const Duration(seconds: 10),
        onTimeout: () => null,
      );

      if (isMihomo) {
        _setEasyStage(EasyStage.connecting, 'Mihomo');
        await connect();
        if (await _waitForConnected(const Duration(seconds: 30))) {
          _setEasyStage(EasyStage.verifying);
          if (await _verifyExit()) {
            _setEasyStage(EasyStage.connected);
            return;
          }
        }
        _setEasyStage(EasyStage.failed, error ?? 'Mihomo did not connect');
        return;
      }

      // Auto-scan only when the worker has no clean IPs yet: a full scan on
      // every press would add half a minute to a connection that already works.
      if (deployments.isNotEmpty && readList('vless.cleanIps').isEmpty) {
        _setEasyStage(EasyStage.scanning);
        await _autoScanCleanIps();
      }

      _setEasyStage(EasyStage.measuring);
      final candidates = await _measureEasyCandidates();
      if (candidates.isEmpty) {
        throw StateError('No connection type is ready. Finish setup first.');
      }
      final attempts = easyAttempts(candidates);
      for (var i = 0; i < attempts.length; i++) {
        final candidate = attempts[i];
        _setEasyStage(
          EasyStage.connecting,
          '${candidate.label} · ${i + 1}/${attempts.length}',
        );
        await _applyEasyCandidate(candidate);
        await connect();
        final connected = await _waitForConnected(const Duration(seconds: 30));
        if (connected) {
          _setEasyStage(EasyStage.verifying);
          if (await _verifyExit()) {
            _easyVerified.add(candidate.key);
            easyChoice = candidate;
            _setEasyStage(EasyStage.connected);
            return;
          }
        }
        _easyFailures[candidate.key] = (_easyFailures[candidate.key] ?? 0) + 1;
        if (i < attempts.length - 1 || status != VpnStatus.disconnected) {
          await disconnect();
          await _waitForDisconnected();
        }
      }
      _setEasyStage(
        EasyStage.failed,
        error ?? 'None of the routes produced a working exit',
      );
    } catch (e) {
      error = e is StateError ? e.message : '$e';
      _setEasyStage(EasyStage.failed, error!);
    } finally {
      easyRunning = false;
      notifyListeners();
    }
  }

  /// Smart connect on Windows and Linux: the same loop as Android's — check, measure, pick,
  /// prove — over the routes a desktop build can really run. Psiphon has no desktop build and
  /// is left out; every saved node and Proton profile is measured (not only the selected one),
  /// and a route only counts as the winner after a request through the running tunnel comes
  /// back with a different exit address.
  Future<void> _easyConnectDesktop() async {
    if (easyRunning || isBusy) return;
    if (isConnected) {
      await disconnect();
      return;
    }
    easyRunning = true;
    easyChoice = null;
    error = null;
    notifyListeners();
    try {
      _setEasyStage(EasyStage.checkingNetwork);
      await Future<void>.delayed(Duration.zero);
      directIpInfo = await fetchDirectIpInfo().timeout(
        const Duration(seconds: 10),
        onTimeout: () => null,
      );

      if (isMihomo) {
        _setEasyStage(EasyStage.connecting, 'Mihomo');
        await connect();
        if (status == VpnStatus.connected) {
          _setEasyStage(EasyStage.verifying);
          if (await _verifyExit(port: WindowsEngines.mihomoMixedPort)) {
            _setEasyStage(EasyStage.connected);
            return;
          }
        }
        _setEasyStage(EasyStage.failed, error ?? 'Mihomo did not connect');
        return;
      }

      _setEasyStage(EasyStage.measuring);
      final candidates = await _measureEasyCandidates(allNodes: true);
      if (candidates.isEmpty) {
        throw StateError('No connection type is ready. Finish setup first.');
      }
      final attempts = easyAttempts(candidates);
      for (var i = 0; i < attempts.length; i++) {
        final candidate = attempts[i];
        _setEasyStage(
          EasyStage.connecting,
          '${candidate.label} · ${i + 1}/${attempts.length}',
        );
        await _applyEasyCandidate(candidate);
        await connect();
        // A cold Tor or a fresh WARP registration can take a while on a desktop.
        final connected = await _waitForConnected(const Duration(seconds: 45));
        if (connected) {
          _setEasyStage(EasyStage.verifying);
          if (await _verifyExit()) {
            _easyVerified.add(candidate.key);
            easyChoice = candidate;
            _setEasyStage(EasyStage.connected);
            return;
          }
        }
        _easyFailures[candidate.key] =
            (_easyFailures[candidate.key] ?? 0) + 1;
        if (status != VpnStatus.disconnected) {
          await disconnect();
          await _waitForDisconnected();
        }
      }
      _setEasyStage(
        EasyStage.failed,
        error ?? 'None of the routes produced a working exit',
      );
    } catch (e) {
      error = e is StateError ? e.message : '$e';
      _setEasyStage(EasyStage.failed, error!);
    } finally {
      easyRunning = false;
      notifyListeners();
    }
  }

  /// A short, bounded scan of the bundled clean-IP pool; the best answers are
  /// added to the selected deployment's Clean IPs.
  Future<void> _autoScanCleanIps() async {
    try {
      final pool = await MiliCatalog.loadIpPool();
      if (pool.ips.isEmpty) return;
      final entries = [...pool.ips]..shuffle();
      final sample = entries.take(32).toList();
      final scanner = MiliLiveScanner();
      final last = await scanner
          .scan(
            entries: sample,
            port: 443,
            concurrency: 16,
            timeout: const Duration(milliseconds: 900),
            maxResults: 6,
          )
          .last
          .timeout(
            const Duration(seconds: 12),
            onTimeout: () => (
              tested: 0,
              total: sample.length,
              results: const <MiliScanResult>[],
            ),
          );
      if (last.results.isEmpty) return;
      installScannedIPs(
        last.results.map((r) => r.ip).toList(),
        protocol: 'vless',
        port: 443,
      );
    } catch (_) {
      // A scan failure must not stop the connection attempt.
    }
  }

  /// Every route the app can try, with its measured latency.
  ///
  /// With [allNodes] each saved node and Proton profile becomes its own candidate, so the
  /// engine picks the node that answers instead of the one that happened to be selected.
  Future<List<EasyCandidate>> _measureEasyCandidates({
    bool allNodes = false,
  }) async {
    final candidates = <EasyCandidate>[];

    void add(
      ConnectionMode mode,
      String label, {
      String? endpoint,
      int port = 443,
      int? staticLatency,
      String? chainId,
      String? chainName,
      String? chainLink,
      String? deploymentKey,
      String? workerProtocol,
    }) {
      // A failure is remembered against the exact route, so one dead node does not
      // demote its whole protocol, and one blocked worker protocol does not hide
      // the deployment's other protocols.
      final key =
          chainId ??
          chainName ??
          (deploymentKey == null ? mode.name : '$deploymentKey:$workerProtocol');
      candidates.add(
        EasyCandidate(
          mode: mode,
          label: label,
          host: endpoint,
          port: port,
          latencyMs: staticLatency,
          failures: _easyFailures[key] ?? 0,
          verified: _easyVerified.contains(key),
          chainId: chainId,
          chainName: chainName,
          chainLink: chainLink,
          deploymentKey: deploymentKey,
          workerProtocol: workerProtocol,
        ),
      );
    }

    void addNode(ChainProxy chain) {
      final address = _splitEndpoint(_chainEndpoint(chain.link));
      if (address == null) return;
      add(
        ConnectionMode.node,
        chain.name,
        endpoint: address.host,
        port: address.port,
        chainId: chain.id,
      );
    }

    // Worker and Pages deployments are the routes this app is built around, so the
    // engine gives each of them the full setting ladder: the protocol in use first,
    // then the other three. A blocked WebSocket path still leaves XHTTP, Trojan and
    // Shadowsocks to try on the same host, which is exactly what a user would do by
    // hand in Settings.
    const workerProtocols = <String>[
      'vless_ws',
      'vless_xhttp',
      'trojan_ws',
      'shadowsocks_ws',
    ];
    final ladder = <String>[
      device.workerProtocol,
      for (final p in workerProtocols)
        if (p != device.workerProtocol) p,
    ];
    final chosenKey = selected == null
        ? null
        : deploymentKey(selected!.account, selected!.deployment);
    final deployTargets = allNodes
        ? deployments.take(3).toList()
        : deployments
              .where(
                (d) =>
                    chosenKey == null ||
                    deploymentKey(d.account, d.deployment) == chosenKey,
              )
              .take(1)
              .toList();
    for (final target in deployTargets) {
      final host = target.deployment.customDomain ?? target.deployment.host;
      final pages = target.deployment.type == WorkerType.pages;
      final key = deploymentKey(target.account, target.deployment);
      // The selected deployment tries every protocol; the others get the protocol
      // already in use, so a long list of deployments cannot exhaust the attempts.
      final protocols = allNodes && chosenKey == key ? ladder : ladder.take(1);
      for (final protocol in protocols) {
        add(
          ConnectionMode.worker,
          '${pages ? 'Pages' : 'Worker'} · ${_protocolShortName(protocol)}',
          endpoint: host,
          deploymentKey: key,
          workerProtocol: protocol,
        );
      }
    }
    final warp = _splitEndpoint(profile.warp.endpoints.firstOrNull ?? '');
    if (profile.warp.account != null && warp != null) {
      add(ConnectionMode.warp, 'WARP', endpoint: warp.host, port: warp.port);
    }
    final masque = _splitEndpoint(profile.masque.endpoints.firstOrNull ?? '');
    if (profile.masque.account != null && masque != null) {
      add(ConnectionMode.masque, 'MASQUE', endpoint: masque.host, port: masque.port);
    }
    if (allNodes) {
      for (final chain in usableChains) {
        addNode(chain);
      }
    } else if (exitChain case final chain?) {
      addNode(chain);
    }
    final identity = protonIdentity;
    if (identity != null) {
      final profiles = allNodes
          ? protonProfiles.take(16).toList()
          : protonProfiles.take(1).toList();
      for (final proton in profiles) {
        add(
          ConnectionMode.node,
          'Proton · ${proton.server.label}',
          endpoint: proton.server.entryIp,
          port: proton.port,
          chainName: 'Proton · ${proton.server.label}',
          chainLink: proton.link(identity),
        );
      }
    }
    // Psiphon publishes no desktop build, so offering it there would only fail.
    if (!isDesktopPlatform && availableModes.contains(ConnectionMode.psiphon)) {
      add(ConnectionMode.psiphon, 'Psiphon', staticLatency: 350);
    }
    if (availableModes.contains(ConnectionMode.tor)) {
      add(ConnectionMode.tor, 'Tor', staticLatency: 900);
    }

    final measured = await Future.wait(
      candidates.map((c) async {
        if (c.host == null) return c;
        // Two samples, and the slower of the two: one dropped SYN on a filtered network
        // used to mark a working node dead, and a lucky fast handshake is not stability.
        final samples = await Future.wait([
          _tcpProbe(c.host!, c.port),
          _tcpProbe(c.host!, c.port),
        ]);
        final alive = samples.whereType<int>().toList()..sort();
        return c.withLatency(alive.isEmpty ? null : alive.last);
      }),
    );
    return measured;
  }

  /// A short protocol name for the easy-mode label.
  static String _protocolShortName(String protocol) => switch (protocol) {
    'vless_xhttp' => 'XHTTP',
    'trojan_ws' => 'Trojan',
    'shadowsocks_ws' => 'SS',
    _ => 'VLESS',
  };

  Future<void> _applyEasyCandidate(EasyCandidate candidate) async {
    if (candidate.workerProtocol != null) {
      write('device.connection.workerProtocol', candidate.workerProtocol);
    }
    if (candidate.deploymentKey != null) {
      final target = deployments
          .where(
            (d) =>
                deploymentKey(d.account, d.deployment) == candidate.deploymentKey,
          )
          .firstOrNull;
      if (target != null) selectDeployment(target.account, target.deployment);
    }
    if (candidate.chainLink != null) {
      final chain = ChainProxy(
        id: newChainId(),
        name: candidate.chainName ?? 'Node',
        link: candidate.chainLink!,
      );
      final kept = profile.chains
          .where((c) => !c.name.startsWith('Proton · '))
          .map((c) => c.toJson())
          .toList();
      write('chains', [...kept, chain.toJson()]);
      write('device.exit.chains.node', chain.id);
    } else if (candidate.mode == ConnectionMode.node && candidate.chainId != null) {
      write('device.exit.chains.node', candidate.chainId!);
    }
    setMode(candidate.mode);
    notifyListeners();
  }

  Future<bool> _waitForConnected(Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (status == VpnStatus.connected) return true;
      if (status == VpnStatus.disconnected && error != null) return false;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return status == VpnStatus.connected;
  }

  Future<void> _waitForDisconnected() async {
    for (var i = 0; i < 25 && status != VpnStatus.disconnected; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  /// True when a proxied lookup returns an IP that differs from the one seen
  /// before connecting. Only the address is checked here (short timeout); the
  /// full location/ISP lookup continues in the background for the dashboard.
  Future<bool> _verifyExit({int port = LocalProxy.port}) async {
    // Twice: a cold TLS path (a fresh Tor circuit, a just-registered WARP peer) can miss
    // the first request without the route being wrong.
    for (var attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }
      final client = proxiedClient(port);
      try {
        final ip = await fetchExitIp(client: client).timeout(
          const Duration(seconds: 18),
          onTimeout: () => null,
        );
        if (ip == null) continue;
        // The same address means the traffic never entered the tunnel.
        if (directIpInfo != null && directIpInfo!.ip == ip) return false;
        unawaited(refreshMyIps());
        return true;
      } catch (_) {
        // The next attempt may get through.
      } finally {
        client.close();
      }
    }
    return false;
  }

  Future<int?> _tcpProbe(
    String host,
    int port, {
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    final watch = Stopwatch()..start();
    Socket? socket;
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
      watch.stop();
      return watch.elapsedMilliseconds.clamp(1, 9999);
    } catch (_) {
      return null;
    } finally {
      socket?.destroy();
    }
  }

  ({String host, int port})? _splitEndpoint(String endpoint) {
    final value = endpoint.trim();
    if (value.isEmpty) return null;
    if (value.startsWith('[')) {
      final end = value.indexOf(']');
      if (end < 0) return null;
      final port = int.tryParse(value.substring(end + 1).replaceFirst(':', ''));
      if (port == null) return null;
      return (host: value.substring(1, end), port: port);
    }
    final colon = value.lastIndexOf(':');
    if (colon <= 0) return null;
    final port = int.tryParse(value.substring(colon + 1));
    if (port == null) return null;
    return (host: value.substring(0, colon), port: port);
  }

  String _chainEndpoint(String link) {
    final info = ChainInfo.of(link);
    if (info != null) return info.address;
    try {
      final uri = Uri.parse(link);
      return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
    } catch (_) {
      return '';
    }
  }

  // endregion

  // region Cloudflare API access

  /// Runs [action] with the API (routing and fallbacks are [CloudflareClient]'s).
  Future<T> _withApi<T>(
    String token,
    Future<T> Function(CloudflareApi api) action,
  ) async {
    final api = CloudflareApi(token);
    try {
      return await action(api);
    } finally {
      api.close();
    }
  }

  /// [_withApi], with Cloudflare's errors as [StateError]s for the UI.
  Future<T> _cf<T>(
    String token,
    Future<T> Function(CloudflareApi api) action,
  ) async {
    try {
      return await _withApi(token, action);
    } on CloudflareException catch (e) {
      throw StateError(e.message);
    }
  }

  // endregion

  // region deployments

  final _deploying = <String>{};
  final _deployAgain = <String>{};

  /// Why a deployment's last redeploy failed, by [deploymentKey].
  final deployErrors = <String, String>{};

  bool isDeploying(SavedCfAccount a, Deployment d) =>
      _deploying.contains(deploymentKey(a, d));

  /// A newer worker script than [d]'s is bundled.
  static bool updateAvailable(Deployment d) =>
      d.version < CloudflareApi.workerVersion;

  ({SavedCfAccount account, Deployment deployment})? _find(
    String accountId,
    WorkerType type,
  ) {
    final a = cfAccounts.where((a) => a.id == accountId).firstOrNull;
    final d = a?.deployment(type);
    return a == null || d == null ? null : (account: a, deployment: d);
  }

  /// Replaces [d] (by type) in [account] and saves.
  void _putDeployment(SavedCfAccount account, Deployment d) {
    final current = cfAccounts.where((a) => a.id == account.id).firstOrNull;
    if (current == null) return;
    unawaited(
      _saveAccounts([
        for (final a in cfAccounts)
          a.id == account.id ? current.withDeployment(d) : a,
      ]),
    );
  }

  /// Deploys the bundled script with the deployment's current ENV (also the script update).
  /// One at a time per deployment: a change while one runs deploys again after it.
  Future<void> redeploy(SavedCfAccount account, WorkerType type) async {
    final key = '${account.id}/${type.name}';
    if (!_deploying.add(key)) {
      _deployAgain.add(key);
      return;
    }
    deployErrors.remove(key);
    notifyListeners();
    try {
      do {
        _deployAgain.remove(key);
        final e = _find(account.id, type);
        if (e == null) break;
        final d = e.deployment;
        final env = CloudflareApi.encodeEnv(
          uuid: e.account.uuid,
          proxyIps: d.vless.proxyIps,
          fallbackUrl: d.vless.fallbackUrl ?? '',
        );
        final host = await _withApi(
          e.account.token,
          (api) => type == WorkerType.pages
              ? api.deployPages(e.account.id, d.name, env, create: false)
              : api.deployWorker(
                  e.account.id,
                  d.name,
                  env,
                  placement: d.vless.placement,
                  placementRegion: d.vless.placementRegion,
                ),
        );
        final now = _find(account.id, type);
        if (now != null) {
          _putDeployment(
            now.account,
            now.deployment.copyWith(
              host: host,
              version: CloudflareApi.workerVersion,
              pending: _deployAgain.contains(key),
            ),
          );
        }
      } while (_deployAgain.contains(key));
    } catch (e) {
      _deployAgain.remove(key);
      deployErrors[key] = e is CloudflareException ? e.message : '$e';
    } finally {
      _deploying.remove(key);
      notifyListeners();
    }
  }

  /// Redeploys what's due: changes that didn't deploy, and scripts older than
  /// [CloudflareApi.minWorkerVersion] (e.g. the app installed again after a long while).
  void _redeployDue() {
    for (final e in deployments) {
      final d = e.deployment;
      if (d.pending || d.version < CloudflareApi.minWorkerVersion) {
        unawaited(redeploy(e.account, d.type));
      }
    }
  }

  // endregion

  // region usage

  /// Refreshes the 24-hour Workers request usage for the selected deployment's account.
  Future<void> refreshUsage() async {
    final s = selected, w = worker;
    if (s == null || w == null || loadingUsage) return;
    loadingUsage = true;
    usageError = null;
    notifyListeners();
    try {
      // Pages Functions are reported under the project name, like Workers scripts.
      usage = await _withApi(
        s.account.token,
        (api) => api.workerUsage(w.accountId, w.name),
      );
    } catch (e) {
      usageError = e is CloudflareException
          ? e.message
          : 'Could not load usage';
    } finally {
      loadingUsage = false;
      notifyListeners();
    }
  }

  // endregion

  // region worker

  /// Waits for the selected deployment to come online: a WebSocket handshake, as a VPN client
  /// would start one. New workers.dev / pages.dev hosts take a little while to go live.
  /// Returns false if it's still unreachable (~2 minutes).
  Future<bool> waitForWorkerOnline() async {
    final w = worker;
    if (w == null) return false;
    for (var i = 0; i < 40; i++) {
      try {
        final socket = await WebSocket.connect('wss://${w.host}/')
            .timeout(const Duration(seconds: 10));
        await socket.close();
        return true;
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 3));
      }
    }
    return false;
  }

  ({SavedCfAccount account, Deployment deployment}) _manageable() =>
      selected ??
      (throw StateError('No VPN worker yet. Add a Cloudflare account first.'));

  /// Routes [hostname] to the selected deployment in Cloudflare (replacing its previous one).
  Future<void> setCustomDomain(String hostname) async {
    final s = _manageable();
    final w = worker!;
    if (hostname == w.customDomain) return;
    await _cf(s.account.token, (api) async {
      if (w.customDomain != null) {
        await api.detachCustomDomain(w, w.customDomain!);
      }
      await api.attachCustomDomain(w, hostname);
    });
    _putDeployment(
      s.account,
      s.deployment.copyWith(customDomain: () => hostname),
    );
    _markChangedWhileConnected();
  }

  /// Detaches the selected deployment's custom domain in Cloudflare.
  Future<void> removeCustomDomain() async {
    final s = _manageable();
    final w = worker!;
    final domain = w.customDomain;
    if (domain == null) return;
    await _cf(s.account.token, (api) => api.detachCustomDomain(w, domain));
    _putDeployment(s.account, s.deployment.copyWith(customDomain: () => null));
    _markChangedWhileConnected();
  }

  // endregion

  // region Cloudflare accounts

  Future<void> _saveAccounts(List<SavedCfAccount> accounts) async {
    cfAccounts = accounts;
    _profile = null;
    notifyListeners();
    await _secrets.write(
      key: _kSecretAccounts,
      value: jsonEncode(cfAccounts.map((a) => a.toJson()).toList()),
    );
  }

  /// Checks [token]; returns it cleaned up, its user's email and the accounts it can access.
  Future<({String token, String email, List<CfAccount> accounts})> checkCfToken(
    String token,
  ) async {
    final CloudflareApi api;
    try {
      api = CloudflareApi(token);
    } on CloudflareException catch (e) {
      throw StateError(e.message);
    }
    try {
      final accounts = await api.accounts();
      if (accounts.isEmpty) {
        throw StateError('This token has no account access');
      }
      return (
        token: api.token,
        email: await api.userEmail(),
        accounts: accounts,
      );
    } on CloudflareException catch (e) {
      throw StateError(e.message);
    } finally {
      api.close();
    }
  }

  /// Deploys a fresh [type] worker in [accountId] with [uuid] in its ENV; nothing is saved (see
  /// [addCfAccount]). Through Network failures throw [NetworkStateError].
  Future<Deployment> deployFresh({
    required String token,
    required String accountId,
    required WorkerType type,
    required String uuid,
  }) async {
    final env = CloudflareApi.encodeEnv(
      uuid: uuid,
      proxyIps: const [],
      fallbackUrl: '',
    );
    final api = CloudflareApi(token);
    try {
      final name = await api.freeName(accountId, type);
      final host = type == WorkerType.pages
          ? await api.deployPages(accountId, name, env, create: true)
          : await api.deployWorker(accountId, name, env);
      return Deployment(
        type: type,
        name: name,
        host: host,
        version: CloudflareApi.workerVersion,
      );
    } on CloudflareException catch (e) {
      throw StateError(e.message);
    } catch (e) {
      if (isNetworkError(e)) {
        throw NetworkStateError("Can't reach Cloudflare: $e");
      }
      rethrow;
    } finally {
      api.close();
    }
  }

  /// Saves [account] once its Workers and Pages are both deployed, and selects it unless a usable
  /// deployment already is. Adding an account again replaces it: its earlier workers are deleted
  /// from Cloudflare (best effort).
  Future<void> addCfAccount({
    required String token,
    required String email,
    required CfAccount account,
    required String uuid,
    required List<Deployment> deployments,
  }) async {
    final earlier = cfAccounts.where((a) => a.id == account.id).firstOrNull;
    if (earlier != null) {
      await _deleteDeployments(earlier).catchError((_) {});
    }
    final saved = SavedCfAccount(
      id: account.id,
      name: account.name,
      token: token,
      email: email,
      uuid: uuid,
      deployments: [...deployments]
        ..sort((a, b) => a.type.index.compareTo(b.type.index)),
    );
    final wasUsable = selected != null && selected!.account.id != account.id;
    await _saveAccounts([
      ...cfAccounts.where((a) => a.id != account.id),
      saved,
    ]);
    if (!wasUsable) selectDeployment(saved, saved.deployments.first);
  }

  /// Deletes [deployments] of [accountId] from Cloudflare, custom domains first (see
  /// CloudflareApi.deleteDeployment). The setup wizard uses it for a half-deployed account it
  /// skips.
  Future<void> deleteFresh({
    required String token,
    required String accountId,
    required List<Deployment> deployments,
  }) async {
    final api = CloudflareApi(token);
    try {
      for (final d in deployments) {
        await api.deleteDeployment(
          ActiveWorker(
            accountId: accountId,
            name: d.name,
            type: d.type,
            host: d.host,
            customDomain: d.customDomain,
          ),
        );
      }
    } finally {
      api.close();
    }
  }

  Future<void> _deleteDeployments(SavedCfAccount account) =>
      _cf(account.token, (api) async {
        for (final d in account.deployments) {
          await api.deleteDeployment(
            ActiveWorker(
              accountId: account.id,
              name: d.name,
              type: d.type,
              host: d.host,
              customDomain: d.customDomain,
            ),
          );
        }
      });

  /// Removes the account: its custom domains and workers from Cloudflare, then the account from
  /// this device. With [cleanUp] false (Cloudflare couldn't be reached or refused), only the
  /// latter. Network failures throw [NetworkStateError].
  Future<void> removeCfAccount(
    SavedCfAccount account, {
    bool cleanUp = true,
  }) async {
    if (selected?.account.id == account.id &&
        status != VpnStatus.disconnected) {
      await disconnect();
    }
    if (cleanUp) {
      try {
        await _deleteDeployments(account);
      } on StateError {
        rethrow;
      } catch (e) {
        if (isNetworkError(e)) {
          throw NetworkStateError("Can't reach Cloudflare: $e");
        }
        rethrow;
      }
    }
    await _saveAccounts(cfAccounts.where((a) => a.id != account.id).toList());
  }

  // endregion
}

/// Makes [AppState] available to the widget tree.
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child})
    : super(notifier: state);

  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;

  /// Access without subscribing to rebuilds (for callbacks).
  static AppState read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
