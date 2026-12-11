import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'local_proxy.dart';

/// An exit IP with what the geo lookup knows about it.
class IpInfo {
  final String ip;
  final String? country;
  final String? countryName;
  final String? city;
  final String? region;
  final String? isp;
  final String? asn;
  final double? latitude;
  final double? longitude;

  const IpInfo({
    required this.ip,
    this.country,
    this.countryName,
    this.city,
    this.region,
    this.isp,
    this.asn,
    this.latitude,
    this.longitude,
  });

  /// "Amsterdam · Netherlands", or the country alone when the city is unknown.
  String get place {
    final parts = [
      if (city != null && city!.isNotEmpty) city,
      if (countryName != null && countryName!.isNotEmpty)
        countryName
      else if (country != null && country!.isNotEmpty)
        country,
    ].whereType<String>();
    return parts.join(' · ');
  }

  /// The network operator, when the provider returned one.
  String? get network {
    final value = isp ?? asn;
    return value == null || value.isEmpty ? null : value;
  }

  IpInfo withGeo(IpInfo geo) => IpInfo(
    ip: ip,
    country: geo.country,
    countryName: geo.countryName,
    city: geo.city,
    region: geo.region,
    isp: geo.isp,
    asn: geo.asn,
    latitude: geo.latitude,
    longitude: geo.longitude,
  );
}

/// The two exit IPs the MiliConfig panel shows: one for sites behind Cloudflare
/// (reached through the worker's proxy IP) and one for all other sites.
class MyIps {
  final IpInfo? cloudflare;
  final IpInfo? other;
  const MyIps({this.cloudflare, this.other});

  /// The IP a normal site sees, falling back to the Cloudflare one.
  IpInfo? get primary => other ?? cloudflare;
}

/// Plain-text endpoints that echo the caller's IPv4, in the order tried. All of
/// them are reached through the tunnel, so the answer is the real exit.
const ipEchoUrls = [
  'https://ipv4.icanhazip.com',
  'https://api.ipify.org',
  'https://ifconfig.me/ip',
  'https://checkip.amazonaws.com',
];

const _cloudflareTraceUrl = 'https://www.cloudflare.com/cdn-cgi/trace';

/// Looks up both IPs through [proxyPort] (the tunnel's local proxy); the app's own
/// traffic is excluded from the VPN, so a direct request would show the real IP.
Future<MyIps> fetchMyIps({
  required int proxyPort,
  http.Client? client,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final ownClient = client == null;
  final httpClient = client ?? proxiedClient(proxyPort);
  try {
    final results = await Future.wait([
      _cloudflareExit(httpClient, timeout),
      _regularExit(httpClient, timeout),
    ]);
    return MyIps(cloudflare: results[0], other: results[1]);
  } finally {
    if (ownClient) httpClient.close();
  }
}

/// Just the exit IP, with a short per-source timeout. Easy mode uses it to
/// verify the tunnel quickly; the full geo lookup can wait until the dashboard
/// refreshes.
Future<String?> fetchExitIp({
  http.Client? client,
  Duration timeout = const Duration(seconds: 4),
}) async {
  final ownClient = client == null;
  final httpClient = client ?? proxiedClient(null);
  try {
    // The first two echoes are enough for a yes/no check; the full list is for
    // the display lookup.
    return await _exitIp(
      httpClient,
      timeout,
      sources: ipEchoUrls.take(2).toList(),
    );
  } finally {
    if (ownClient) httpClient.close();
  }
}

/// The tunnel exit with its geo data, using the same echo/geo fallbacks as
/// [fetchMyIps]. Used by the IP/DNS inspector so a blocked provider does not
/// leave it empty.
Future<IpInfo?> fetchExitInfo({
  http.Client? client,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final ownClient = client == null;
  final httpClient = client ?? proxiedClient(null);
  try {
    return await _regularExit(httpClient, timeout);
  } finally {
    if (ownClient) httpClient.close();
  }
}

/// The public IP of this phone without the tunnel, for the smart engine's
/// before/after check. Null when the network is down or every echo is blocked.
Future<IpInfo?> fetchDirectIpInfo({
  http.Client? client,
  Duration timeout = const Duration(seconds: 8),
}) async {
  final ownClient = client == null;
  final httpClient = client ?? proxiedClient(null);
  try {
    return await _regularExit(httpClient, timeout);
  } finally {
    if (ownClient) httpClient.close();
  }
}

Future<IpInfo?> _regularExit(http.Client client, Duration timeout) async {
  final ip = await _exitIp(client, timeout);
  if (ip == null) return null;
  final geo = await _lookupGeo(client, ip, timeout);
  return IpInfo(ip: ip).withGeo(geo ?? const IpInfo(ip: ''));
}

/// icanhazip is reached through the Cloudflare worker's proxy IP, so it reports
/// the exit Cloudflare-fronted sites see.
Future<IpInfo?> _cloudflareExit(http.Client client, Duration timeout) async {
  final ip = await _text(client, 'https://ipv4.icanhazip.com', timeout);
  final parsed = ip == null ? null : InternetAddress.tryParse(ip);
  if (parsed == null) return null;
  final geo = await _lookupGeo(client, parsed.address, timeout);
  return IpInfo(ip: parsed.address).withGeo(geo ?? IpInfo(ip: parsed.address));
}

Future<String?> _exitIp(
  http.Client client,
  Duration timeout, {
  List<String> sources = ipEchoUrls,
}) async {
  for (final url in sources) {
    final body = await _text(client, url, timeout);
    final ip = body == null ? null : InternetAddress.tryParse(body);
    if (ip != null) return ip.address;
  }
  // Cloudflare's trace also reports the address, and is rarely blocked.
  final body = await _text(client, _cloudflareTraceUrl, timeout);
  if (body != null) {
    final fields = parseTrace(body);
    final ip = InternetAddress.tryParse(fields['ip'] ?? '');
    if (ip != null) return ip.address;
  }
  return null;
}

Future<String?> _text(http.Client client, String url, Duration timeout) async {
  try {
    final response = await client
        .get(
          Uri.parse(url),
          headers: const {
            'Accept': 'text/plain',
            'Cache-Control': 'no-cache',
          },
        )
        .timeout(timeout);
    if (response.statusCode != 200) return null;
    return response.body.trim();
  } catch (_) {
    return null;
  }
}

/// `key=value` lines of `/cdn-cgi/trace` (also used for the worker edge probe).
Map<String, String> parseTrace(String body) {
  final trace = <String, String>{};
  for (final line in body.split('\n')) {
    final separator = line.indexOf('=');
    if (separator <= 0) continue;
    trace[line.substring(0, separator).trim()] = line
        .substring(separator + 1)
        .trim();
  }
  return trace;
}

Future<IpInfo?> _lookupGeo(http.Client client, String ip, Duration timeout) async {
  final providers = <Future<IpInfo?> Function()>[
    () async => parseIpInfo(
      await _json(client, 'https://ipinfo.io/$ip/json', timeout),
    ),
    () async => parseIpApiCo(
      await _json(client, 'https://ipapi.co/$ip/json/', timeout),
    ),
    () async => parseIpWhoIs(
      await _json(client, 'https://ipwho.is/$ip', timeout),
    ),
    () async => parseIpApiCom(
      await _json(
        client,
        Uri.http('ip-api.com', '/json/$ip', {
          'fields': 'status,message,query,countryCode,country,city,regionName,isp,as,lat,lon',
        }).toString(),
        timeout,
      ),
    ),
  ];
  for (final provider in providers) {
    try {
      final info = await provider();
      if (info != null && info.ip == ip) return info;
    } catch (_) {
      // The next provider may answer; the exit IP is still valid without geo.
    }
  }
  return null;
}

Future<Map<String, dynamic>?> _json(
  http.Client client,
  String url,
  Duration timeout,
) async {
  try {
    final response = await client.get(Uri.parse(url)).timeout(timeout);
    if (response.statusCode != 200) return null;
    final decoded = jsonDecode(response.body);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
  } catch (_) {
    return null;
  }
}

/// ipinfo.io/json.
IpInfo? parseIpInfo(Map<String, dynamic>? json) {
  if (json == null) return null;
  final ip = '${json['ip'] ?? ''}'.trim();
  if (InternetAddress.tryParse(ip) == null) return null;
  final loc = '${json['loc'] ?? ''}'.split(',');
  return IpInfo(
    ip: ip,
    country: _code(json['country']),
    city: _string(json['city']),
    region: _string(json['region']),
    isp: _string(json['org']),
    asn: _asn(json['org']),
    latitude: loc.length == 2 ? double.tryParse(loc[0]) : null,
    longitude: loc.length == 2 ? double.tryParse(loc[1]) : null,
  );
}

/// ipapi.co/json.
IpInfo? parseIpApiCo(Map<String, dynamic>? json) {
  if (json == null) return null;
  final ip = '${json['ip'] ?? ''}'.trim();
  if (InternetAddress.tryParse(ip) == null) return null;
  return IpInfo(
    ip: ip,
    country: _code(json['country_code'] ?? json['country']),
    countryName: _string(json['country_name']),
    city: _string(json['city']),
    region: _string(json['region']),
    isp: _string(json['org']),
    asn: _string(json['asn']),
    latitude: (json['latitude'] as num?)?.toDouble(),
    longitude: (json['longitude'] as num?)?.toDouble(),
  );
}

/// `ipwho.is/<ip>`.
IpInfo? parseIpWhoIs(Map<String, dynamic>? json) {
  if (json == null || json['success'] == false) return null;
  final ip = '${json['ip'] ?? ''}'.trim();
  if (InternetAddress.tryParse(ip) == null) return null;
  final connection = json['connection'];
  return IpInfo(
    ip: ip,
    country: _code(json['country_code']),
    countryName: _string(json['country']),
    city: _string(json['city']),
    region: _string(json['region']),
    isp: connection is Map ? _string(connection['isp'] ?? connection['org']) : null,
    asn: connection is Map ? _asn(connection['asn']) : null,
    latitude: (json['latitude'] as num?)?.toDouble(),
    longitude: (json['longitude'] as num?)?.toDouble(),
  );
}

/// `ip-api.com/json/<ip>`.
IpInfo? parseIpApiCom(Map<String, dynamic>? json) {
  if (json == null || json['status'] == 'fail') return null;
  final ip = '${json['query'] ?? ''}'.trim();
  if (InternetAddress.tryParse(ip) == null) return null;
  return IpInfo(
    ip: ip,
    country: _code(json['countryCode']),
    countryName: _string(json['country']),
    city: _string(json['city']),
    region: _string(json['regionName']),
    isp: _string(json['isp']),
    asn: _asn(json['as']),
    latitude: (json['lat'] as num?)?.toDouble(),
    longitude: (json['lon'] as num?)?.toDouble(),
  );
}

String? _string(Object? value) {
  final text = '${value ?? ''}'.trim();
  return text.isEmpty ? null : text;
}

String? _code(Object? value) {
  final text = _string(value);
  if (text == null || text.length != 2) return null;
  return text.toUpperCase();
}

/// "AS13335 Cloudflare, Inc." → "AS13335"; ipwho.is returns a bare number.
String? _asn(Object? value) {
  if (value is num) return 'AS${value.toInt()}';
  final text = _string(value);
  if (text == null) return null;
  final match = RegExp(r'AS\d+', caseSensitive: false).firstMatch(text);
  if (match != null) return match.group(0)!.toUpperCase();
  return RegExp(r'^\d+$').hasMatch(text) ? 'AS$text' : null;
}

/// "DE" → 🇩🇪 (regional indicator symbols).
String countryFlag(String code) => String.fromCharCodes(
  code.toUpperCase().codeUnits.map((c) => 0x1F1E6 + c - 0x41),
);

/// HTTP client that goes through the tunnel when [proxyPort] is set.
http.Client proxiedClient(int? proxyPort, {Duration connectTimeout = const Duration(seconds: 15)}) {
  final inner = HttpClient()..connectionTimeout = connectTimeout;
  if (proxyPort != null) LocalProxy.apply(inner, port: proxyPort);
  return IOClient(inner);
}

/// This phone's IPv4 address on a local network (Wi-Fi, hotspot, USB tethering), for
/// devices using its proxy over LAN. Null when it's on none (e.g. mobile data only).
Future<String?> lanIPv4() async {
  // Lower is preferred; mobile data (rmnet/ccmni) and the VPN's own TUN aren't LANs.
  int? rank(String name) => switch (name) {
    _ when name.startsWith('wlan') => 0, // Wi-Fi
    _ when name.startsWith('swlan') || name.startsWith('ap') => 1, // hotspot
    _
        when name.startsWith('rndis') ||
            name.startsWith('usb') ||
            name.startsWith('eth') =>
      2, // tethering
    _ => null,
  };
  try {
    final found = <(int, String)>[
      for (final i in await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      ))
        if (rank(i.name) case final r?)
          for (final a in i.addresses)
            if (!a.isLoopback && !a.isLinkLocal) (r, a.address),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return found.firstOrNull?.$2;
  } catch (_) {
    return null;
  }
}
