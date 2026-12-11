import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:pointycastle/digests/sha256.dart';

import '../models/settings.dart';
import 'chain_proxy.dart';
import 'ed25519.dart';

/// Proton VPN, without an account: the official app's `credentialless` session
/// (scope `vpn`), the free server list, and a certificate for our own key.
///
/// The flow mirrors Nova-Android's `ProtonApi` / `ProtonProfileStore`:
///   1. an unauthenticated session (`/auth/v4/sessions`),
///   2. a credentialless session (`/auth/v4/credentialless`, scope `vpn`),
///   3. the free logicals (`/vpn/logicals?Tier=0`),
///   4. register the ed25519 public key (`/vpn/v1/certificate`).
///
/// Only public server facts are bundled (entry IP, peer key, name, country);
/// every install derives and registers its own key. That is the same rule
/// Nova follows, and it keeps one account from being shared by every APK.
const protonApiHosts = ['https://vpn-api.proton.me', 'https://api.protonvpn.ch'];
const protonAppVersion = 'android-vpn@5.20.21.0';
const protonChallengeFrameKey = 'vpn-android-v4-challenge-0';
const protonChallengeVersion = '2.0.7';
// No spaces after the commas: the share link percent-encodes them as "+", which the
// wireguard:// parser keeps literal (base64 keys may contain one), and Xray then fails
// with `netip.ParsePrefix("+2a07:…")` when the tunnel starts.
const protonInterfaceAddress = '10.2.0.2/32,2a07:b944::2:2/128';
const protonInterfaceDns = '10.2.0.1,2a07:b944::2:1';
const protonInterfaceMtu = 1420;
const protonDefaultPort = 51820;
const protonSelectablePorts = [80, 88, 123, 443, 500, 1194, 1224, 4500, 4569, 5060, 51820];
const protonBundledNodesAsset = 'assets/proton/proton_nodes.json';

/// A user-facing Proton failure (API, network or protocol).
class ProtonException implements Exception {
  final String message;
  const ProtonException(this.message);
  @override
  String toString() => message;
}

/// The install's Proton identity: a 32-byte seed. The ed25519 public key is
/// registered once; the WireGuard private key is derived from the same seed, so
/// every profile uses the same peer and the certificate covers them all.
class ProtonIdentity {
  final String seedBase64;

  const ProtonIdentity(this.seedBase64);

  Uint8List get seed => base64Decode(seedBase64);

  String get privateKeyBase64 =>
      base64Encode(ed25519ToX25519PrivateKey(seed));

  String get publicKeyPem => ed25519PublicKeyPem(seed);

  /// A fresh random seed, from [Random.secure] unless a test supplies one.
  factory ProtonIdentity.generate([Random? random]) {
    final rng = random ?? Random.secure();
    final bytes = Uint8List.fromList(
      List<int>.generate(32, (_) => rng.nextInt(256)),
    );
    return ProtonIdentity(base64Encode(bytes));
  }

  static ProtonIdentity? fromStored(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final seed = base64Decode(raw);
      if (seed.length != 32) return null;
      return ProtonIdentity(raw);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> toJson() => {'seed': seedBase64};
}

class ProtonSession {
  final String uid;
  final String accessToken;
  final String refreshToken;
  const ProtonSession({
    required this.uid,
    required this.accessToken,
    required this.refreshToken,
  });
}

/// One free Proton WireGuard endpoint.
class ProtonServer {
  final String name;
  final String country;
  final String city;
  final String entryIp;
  final String peerPublicKey;
  final int load;
  final double score;

  const ProtonServer({
    required this.name,
    required this.country,
    required this.city,
    required this.entryIp,
    required this.peerPublicKey,
    this.load = 100,
    this.score = 0,
  });

  String get place => city.isEmpty ? country : '$country · $city';

  String get label => name.isEmpty ? entryIp : name;

  Map<String, dynamic> toJson() => {
    'server_name': name,
    'country': country,
    'city': city,
    'entry_ip': entryIp,
    'peer_public_key': peerPublicKey,
    'load': load,
    'score': score,
  };

  factory ProtonServer.fromJson(Map<String, dynamic> json) => ProtonServer(
    name: '${json['server_name'] ?? ''}'.trim(),
    country: '${json['country'] ?? ''}'.trim(),
    city: '${json['city'] ?? ''}'.trim(),
    entryIp: '${json['entry_ip'] ?? ''}'.trim(),
    peerPublicKey: '${json['peer_public_key'] ?? ''}'.trim(),
    load: (json['load'] as num?)?.toInt() ?? 100,
    score: (json['score'] as num?)?.toDouble() ?? 0,
  );

  ProtonServer copyWith({int? load}) => ProtonServer(
    name: name,
    country: country,
    city: city,
    entryIp: entryIp,
    peerPublicKey: peerPublicKey,
    load: load ?? this.load,
    score: score,
  );
}

/// A server with its measured latency (null when it did not answer).
class ProtonPing {
  final ProtonServer server;
  final int? latencyMs;
  const ProtonPing(this.server, this.latencyMs);

  bool get alive => latencyMs != null;
}

/// A generated Proton profile: one endpoint and the port to dial.
class ProtonProfile {
  final ProtonServer server;
  final int port;
  final int? latencyMs;
  const ProtonProfile({required this.server, required this.port, this.latencyMs});

  /// The `wireguard://` share link the chain-proxy machinery already understands.
  /// Built by hand because `Uri` rejects an IPv6 host without brackets.
  String link(ProtonIdentity identity) {
    final endpoint = server.entryIp.replaceAll(RegExp(r'^\[|\]$'), '');
    final host = endpoint.contains(':') ? '[$endpoint]' : endpoint;
    final query = Uri(
      queryParameters: {
        'publickey': server.peerPublicKey,
        'address': protonInterfaceAddress,
        'dns': protonInterfaceDns,
        'allowedips': '0.0.0.0/0,::/0',
        'keepalive': '25',
        'mtu': '$protonInterfaceMtu',
      },
    ).query;
    return 'wireguard://${Uri.encodeComponent(identity.privateKeyBase64)}'
        '@$host:$port?$query#${Uri.encodeComponent(server.label)}';
  }

  ChainProxy toChain(ProtonIdentity identity) => ChainProxy(
    id: newChainId(),
    name: 'Proton · ${server.label}',
    link: link(identity),
  );

  Map<String, dynamic> toJson() => {
    'server': server.toJson(),
    'port': port,
    if (latencyMs != null) 'latency_ms': latencyMs,
  };

  factory ProtonProfile.fromJson(Map<String, dynamic> json) => ProtonProfile(
    server: ProtonServer.fromJson(
      Map<String, dynamic>.from(json['server'] as Map? ?? const {}),
    ),
    port: (json['port'] as num?)?.toInt() ?? protonDefaultPort,
    latencyMs: (json['latency_ms'] as num?)?.toInt(),
  );
}

/// Proton's VPN API. Every request walks [hosts] in order; a host that fails at
/// the transport level costs at most [timeout], not the default minute.
class ProtonApi {
  final http.Client _client;
  final List<String> hosts;
  final Duration timeout;
  final bool _ownsClient;

  ProtonApi({http.Client? client, this.hosts = protonApiHosts, this.timeout = const Duration(seconds: 10)})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  void close() {
    if (_ownsClient) _client.close();
  }

  /// A credentialless session, surviving a lost response.
  ///
  /// `/auth/v4/credentialless` ties the session to a user and is not
  /// idempotent: if the request arrived but its answer was lost, the next host
  /// answers `Session already tied to a user`. The old session is spent by
  /// then, so a fresh one is taken and the step repeated exactly once.
  Future<ProtonSession> credentiallessSession(ProtonIdentity identity) async {
    try {
      return await _credentiallessOnce(identity);
    } on ProtonException catch (e) {
      if (!e.message.toLowerCase().contains('already tied')) rethrow;
      return _credentiallessOnce(identity);
    }
  }

  Future<ProtonSession> _credentiallessOnce(ProtonIdentity identity) async {
    final carrier = await _request('POST', '/auth/v4/sessions', body: const {});
    final session = ProtonSession(
      uid: '${carrier['UID'] ?? ''}',
      accessToken: '${carrier['AccessToken'] ?? ''}',
      refreshToken: '${carrier['RefreshToken'] ?? ''}',
    );
    if (session.uid.isEmpty || session.accessToken.isEmpty) {
      throw const ProtonException('Proton returned a session without a token');
    }

    final deviceName = _deviceName(identity);
    final frame = {
      'v': protonChallengeVersion,
      'appLang': 'en',
      'timezone': 'Europe/London',
      'deviceName': deviceName,
      'regionCode': 'GB',
      'timezoneOffset': 0,
      'isJailbreak': false,
      'preferredContentSize': '1.0',
      'storageCapacity': 128000000000.0,
      'isDarkmodeOn': true,
      'keyboards': ['com.google.android.inputmethod.latin'],
    };
    final json = await _request(
      'POST',
      '/auth/v4/credentialless',
      body: {
        'Payload': {protonChallengeFrameKey: frame},
      },
      session: session,
    );
    final scopes = (json['Scopes'] as List? ?? const []).map((e) => '$e').toList();
    if (!scopes.contains('vpn')) {
      throw ProtonException(
        'Proton did not grant the VPN scope (got: ${scopes.join(', ')})',
      );
    }
    final result = ProtonSession(
      uid: '${json['UID'] ?? session.uid}',
      accessToken: '${json['AccessToken'] ?? ''}',
      refreshToken: '${json['RefreshToken'] ?? ''}',
    );
    if (result.accessToken.isEmpty) {
      throw const ProtonException('Proton returned an empty access token');
    }
    return result;
  }

  /// Free logicals only (`Tier=0`, status 1). One physical server per logical,
  /// because the physicals of a logical share the entry IP and peer key.
  Future<List<ProtonServer>> freeServers(ProtonSession session) async {
    final json = await _request(
      'GET',
      '/vpn/logicals?Tier=0',
      session: session,
    );
    final logicals = json['LogicalServers'];
    if (logicals is! List) return const [];
    final servers = <ProtonServer>[];
    for (final raw in logicals) {
      if (raw is! Map) continue;
      if ((raw['Tier'] as num?)?.toInt() != 0) continue;
      if ((raw['Status'] as num?)?.toInt() != 1) continue;
      final physicals = raw['Servers'];
      if (physicals is! List) continue;
      for (final physical in physicals) {
        if (physical is! Map) continue;
        if ((physical['Status'] as num?)?.toInt() != 1) continue;
        final entryIp = '${physical['EntryIP'] ?? ''}'.trim();
        final peerKey = '${physical['X25519PublicKey'] ?? ''}'.trim();
        if (entryIp.isEmpty || peerKey.isEmpty) continue;
        servers.add(
          ProtonServer(
            name: '${raw['Name'] ?? 'PROTON'}'.trim(),
            country: '${raw['ExitCountry'] ?? '??'}'.trim(),
            city: '${raw['City'] ?? ''}'.trim(),
            entryIp: entryIp,
            peerPublicKey: peerKey,
            load: (raw['Load'] as num?)?.toInt() ?? 100,
            score: (raw['Score'] as num?)?.toDouble() ?? 0,
          ),
        );
        break;
      }
    }
    return servers;
  }

  /// Registers [identity]'s public key and returns when the certificate expires.
  Future<DateTime> registerClientKey(
    ProtonSession session,
    ProtonIdentity identity,
  ) async {
    final json = await _request(
      'POST',
      '/vpn/v1/certificate',
      session: session,
      body: {
        'ClientPublicKey': identity.publicKeyPem,
        // Proton refuses a request without this (400: "please provide a valid
        // EC key"); every official client sends it.
        'ClientPublicKeyMode': 'EC',
        'Mode': 'persistent',
        'DeviceName': 'MiliConfig',
      },
    );
    final seconds = (json['ExpirationTime'] as num?)?.toInt() ?? 0;
    if (seconds <= 0) {
      throw const ProtonException('Proton returned a certificate without an expiry');
    }
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    ProtonSession? session,
  }) async {
    Object? lastError;
    for (final host in hosts) {
      try {
        final uri = Uri.parse('$host$path');
        final headers = <String, String>{
          'x-pm-appversion': protonAppVersion,
          'x-pm-apiversion': '3',
          'Accept': 'application/vnd.protonmail.v1+json',
          'User-Agent': 'ProtonVPN/5.20.21.0 (Android 13; MiliConfig)',
          if (session != null) ...{
            'x-pm-uid': session.uid,
            'Authorization': 'Bearer ${session.accessToken}',
          },
          if (body != null) 'Content-Type': 'application/json',
        };
        final response = await (method == 'POST'
                ? _client.post(uri, headers: headers, body: jsonEncode(body))
                : _client.get(uri, headers: headers))
            .timeout(timeout);
        if (response.body.trim().isEmpty) {
          lastError = 'HTTP ${response.statusCode} with an empty body';
          continue;
        }
        final decoded = jsonDecode(response.body);
        if (decoded is! Map) {
          lastError = 'Unexpected response from ${uri.host}';
          continue;
        }
        final json = Map<String, dynamic>.from(decoded);
        if (response.statusCode < 200 || response.statusCode >= 300) {
          final error = '${json['Error'] ?? ''}'.trim();
          lastError = 'HTTP ${response.statusCode}${error.isEmpty ? '' : ': $error'}';
          // A real API answer is not a transport failure: another host repeats
          // it word for word, so stop here and show it.
          if (response.statusCode < 500 && response.statusCode != 429) {
            throw ProtonException('$lastError');
          }
          continue;
        }
        return json;
      } on ProtonException {
        rethrow;
      } catch (e) {
        lastError = '$e';
      }
    }
    throw ProtonException("Can't reach Proton: $lastError");
  }

  static String _deviceName(ProtonIdentity identity) {
    final hash = SHA256Digest().process(identity.seed);
    return base64UrlEncode(hash).replaceAll('=', '').substring(0, 24);
  }
}

/// Parses the bundled node list (the same shape Nova ships), silently skipping
/// entries without an address or a peer key.
List<ProtonServer> parseProtonBundledNodes(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! Map) throw const FormatException('Unexpected Proton node list');
  final nodes = decoded['nodes'];
  if (nodes is! List) return const [];
  final out = <ProtonServer>[];
  for (final node in nodes) {
    if (node is! Map) continue;
    final entryIp = '${node['entry_ip'] ?? ''}'.trim();
    final peerKey = '${node['peer_public_key'] ?? ''}'.trim();
    if (entryIp.isEmpty || peerKey.isEmpty) continue;
    out.add(
      ProtonServer(
        name: '${node['server_name'] ?? ''}'.trim(),
        country: '${node['country'] ?? ''}'.trim(),
        city: '${node['city'] ?? ''}'.trim(),
        entryIp: entryIp,
        peerPublicKey: peerKey,
        load: 50,
      ),
    );
  }
  return out;
}

/// Measures TCP connect time to [host]:443, the same ranking signal Nova uses.
/// UDP liveness is not predicted by it, but the path to the node is the same.
Future<int?> probeProtonLatency(
  String host, {
  int port = 443,
  Duration timeout = const Duration(milliseconds: 1400),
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

/// Pings [servers] with bounded concurrency and returns them fastest first.
/// Servers that did not answer stay at the end, ordered by Proton's load.
Future<List<ProtonPing>> pingProtonServers(
  List<ProtonServer> servers, {
  int concurrency = 12,
  int limit = 64,
  Duration timeout = const Duration(milliseconds: 1400),
  Future<int?> Function(String host)? probe,
}) async {
  final probeHost = probe ?? (host) => probeProtonLatency(host, timeout: timeout);
  final candidates = servers.take(limit).toList();
  final pings = <ProtonPing>[];
  for (var i = 0; i < candidates.length; i += concurrency) {
    final batch = candidates.skip(i).take(concurrency).toList();
    final results = await Future.wait(
      batch.map((server) async => ProtonPing(server, await probeHost(server.entryIp))),
    );
    pings.addAll(results);
  }
  return rankProtonPings(pings);
}

/// Alive servers first (fastest first), then dead ones by load and name.
List<ProtonPing> rankProtonPings(List<ProtonPing> pings) {
  final ranked = [...pings];
  ranked.sort((a, b) {
    final aPing = a.latencyMs, bPing = b.latencyMs;
    if (aPing != null && bPing != null) {
      final byPing = aPing.compareTo(bPing);
      if (byPing != 0) return byPing;
      return a.server.load.compareTo(b.server.load);
    }
    if (aPing != null) return -1;
    if (bPing != null) return 1;
    final byLoad = a.server.load.compareTo(b.server.load);
    if (byLoad != 0) return byLoad;
    return a.server.label.compareTo(b.server.label);
  });
  return ranked;
}

/// The generation steps, so the screen can show exactly what is running.
enum ProtonStage { session, servers, register, measuring, done }

extension ProtonStageText on ProtonStage {
  String get fa => switch (this) {
    ProtonStage.session => 'در حال ساخت نشست پروتون…',
    ProtonStage.servers => 'در حال گرفتن لیست سرورها…',
    ProtonStage.register => 'در حال ثبت کلید دستگاه…',
    ProtonStage.measuring => 'در حال اندازه‌گیری تأخیر…',
    ProtonStage.done => 'پروفایل‌های پروتون آماده‌اند',
  };

  String get en => switch (this) {
    ProtonStage.session => 'Creating a Proton session…',
    ProtonStage.servers => 'Fetching the free server list…',
    ProtonStage.register => 'Registering this device key…',
    ProtonStage.measuring => 'Measuring latency…',
    ProtonStage.done => 'Proton profiles are ready',
  };
}

/// One-shot generation: identity → session → servers → key → profiles.
Future<ProtonGeneration> generateProtonProfiles({
  required ProtonIdentity identity,
  ProtonApi? api,
  http.Client? client,
  int port = protonDefaultPort,
  // Proton's free tier is a handful of countries; the directory lists the rest.
  // Keep enough measured profiles that a busy free server is never the only pick.
  int maxProfiles = 40,
  void Function(ProtonStage stage)? onStage,
  Future<int?> Function(String host)? probe,
}) async {
  final client0 = api ?? ProtonApi(client: client);
  try {
    onStage?.call(ProtonStage.session);
    final session = await client0.credentiallessSession(identity);
    onStage?.call(ProtonStage.servers);
    final servers = await client0.freeServers(session);
    if (servers.isEmpty) {
      throw const ProtonException('Proton returned no free servers');
    }
    onStage?.call(ProtonStage.register);
    final expiry = await client0.registerClientKey(session, identity);
    onStage?.call(ProtonStage.measuring);
    final pings = await pingProtonServers(servers, probe: probe);
    final alive = pings.where((p) => p.alive).toList();
    final chosen = (alive.isEmpty ? pings : alive).take(maxProfiles);
    final profiles = [
      for (final ping in chosen)
        ProtonProfile(
          server: ping.server,
          port: port,
          latencyMs: ping.latencyMs,
        ),
    ];
    onStage?.call(ProtonStage.done);
    return ProtonGeneration(
      profiles: profiles,
      servers: servers,
      certificateExpiry: expiry,
    );
  } finally {
    if (api == null) client0.close();
  }
}

class ProtonGeneration {
  final List<ProtonProfile> profiles;
  final List<ProtonServer> servers;
  final DateTime certificateExpiry;
  const ProtonGeneration({
    required this.profiles,
    required this.servers,
    required this.certificateExpiry,
  });
}
