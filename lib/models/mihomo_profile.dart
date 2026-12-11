import 'dart:convert';

import 'mihomo_routes.dart';

/// A remote subscription for the independent Mihomo client. It is kept in its own
/// SharedPreferences key, so adding or removing it never touches the main VPN profile.
class MihomoSubscription {
  final String id;
  final String name;
  final String url;

  const MihomoSubscription({
    required this.id,
    required this.name,
    required this.url,
  });

  factory MihomoSubscription.fromJson(Map<String, dynamic> json) =>
      MihomoSubscription(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? 'Subscription',
        url: json['url'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'url': url};

  /// Returns a user-readable validation error, or null for a usable HTTP(S) URL.
  /// Subscription URLs may contain signed query parameters; preserve them verbatim.
  static String? validateUrl(String value) {
    final input = value.trim();
    if (input.isEmpty) return 'Subscription URL is required.';
    final uri = Uri.tryParse(input);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return 'Enter a complete subscription URL.';
    }
    if (uri.scheme != 'https' && uri.scheme != 'http') {
      return 'Only HTTP and HTTPS subscription URLs are supported.';
    }
    if (uri.userInfo.isNotEmpty) {
      return 'Credentials in the URL are not supported; use a token query parameter.';
    }
    if (uri.port < 1 || uri.port > 65535) {
      return 'The subscription URL contains an invalid port.';
    }
    return null;
  }

  static List<MihomoSubscription> decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((item) => MihomoSubscription.fromJson(item.cast<String, dynamic>()))
          .where((item) => item.url.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  static String encodeList(List<MihomoSubscription> items) =>
      jsonEncode([for (final item in items) item.toJson()]);
}

/// Builds a complete mihomo config. Mihomo itself understands YAML, URI lists and
/// base64 subscriptions, so every provider is fetched by the core via HTTP and no
/// subscription parser is needed in Dart.
///
/// The routes model (see [MihomoRoutes]) gives the traffic a node per purpose:
/// AI, streaming, development and social each become a proxy group over all
/// providers, and their domains are written as rules before the catch-all.
class MihomoConfigBuilder {
  static const groupName = MihomoRoutes.globalGroup;
  static const testUrl = 'https://www.gstatic.com/generate_204';

  /// A label for a route group in the generated config, from its id.
  static String groupLabel(String id) =>
      id == 'global' ? groupName : '$groupName-${id.toUpperCase()}';

  /// [desktopTun] adds the block Mihomo needs on Windows to own the machine's
  /// traffic (the way NekoBox and Throne run it): a TUN adapter with automatic
  /// routes and DNS hijack, plus Mihomo's own API on loopback. Android builds
  /// its TUN in the VPN service, so it keeps the plain config.
  /// [desktopController] opens mihomo's loopback API, which the Routes page on
  /// Windows reads nodes and delays from. Android uses the bundled library and
  /// needs no API.
  static String build(
    List<MihomoSubscription> subscriptions, {
    MihomoRoutes? routes,
    bool desktopTun = false,
    bool desktopController = false,
    String? controllerSecret,
  }) {
    final plan = routes ?? MihomoRoutes.defaults;
    final providers = StringBuffer();
    final uses = StringBuffer();

    for (var i = 0; i < subscriptions.length; i++) {
      final provider = 'mili_$i';
      uses.writeln('      - $provider');
      providers
        ..writeln('  $provider:')
        ..writeln('    type: http')
        ..writeln('    url: ${_yaml(subscriptions[i].url)}')
        ..writeln('    path: ./providers/$provider.yaml')
        ..writeln('    interval: 86400')
        ..writeln('    health-check:')
        ..writeln('      enable: true')
        ..writeln('      url: ${_yaml(testUrl)}')
        ..writeln('      interval: 300')
        ..writeln('      timeout: 5000');
    }
    final useList = uses.isEmpty ? '' : uses.toString().trimRight();

    final dns = desktopTun
        ? '''
dns:
  enable: true
  ipv6: true
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter:
    - "*.lan"
    - "*.local"
    - localhost.ptlogin2.qq.com
  default-nameserver:
    - 1.1.1.1
    - 8.8.8.8
  nameserver:
    - https://1.1.1.1/dns-query
    - https://8.8.8.8/dns-query
'''
        : '''
dns:
  enable: true
  ipv6: true
  nameserver:
    - 1.1.1.1
    - 8.8.8.8
  fallback:
    - https://1.1.1.1/dns-query
    - https://8.8.8.8/dns-query
''';

    final tun = desktopTun
        ? '''
# Whole-system capture on Windows: the core owns the adapter and its routes.
tun:
  enable: true
  stack: gvisor
  device: MiliMihomo
  mtu: 1500
  auto-route: true
  auto-detect-interface: true
  strict-route: true
  dns-hijack:
    - any:53
    - tcp://any:53
'''
        : '';

    final controller = desktopController || desktopTun
        ? 'external-controller: 127.0.0.1:9090\n'
            '${controllerSecret == null || controllerSecret.isEmpty ? '' : 'secret: ${_yaml(controllerSecret)}\n'}'
        : '';

    // The global group is intentionally provider-first. Putting DIRECT first
    // makes Mihomo select it on a fresh profile, which creates a misleading
    // connected tunnel with no proxy traffic. DIRECT is never injected here;
    // an empty provider therefore fails closed instead of silently bypassing it.
    final groups = StringBuffer();
    groups
      ..writeln('  - name: $groupName')
      ..writeln('    type: select');
    if (useList.isNotEmpty) {
      groups
        ..writeln('    use:')
        ..writeln(useList);
    }

    final rules = StringBuffer();
    for (final route in plan.groups) {
      if (route.isGlobal || !route.enabled) continue;
      final label = route.groupName;
      groups
        ..writeln('  - name: $label')
        ..writeln('    type: ${route.mode == MihomoRouteMode.auto ? 'url-test' : 'select'}');
      if (route.mode == MihomoRouteMode.auto) {
        groups
          ..writeln('    url: ${_yaml(testUrl)}')
          ..writeln('    interval: 300')
          ..writeln('    tolerance: 50');
      }
      // A purpose route never falls back to direct: its domains either go
      // through a subscription node or nowhere, whatever the lock says.
      if (useList.isNotEmpty) {
        groups
          ..writeln('    use:')
          ..writeln(useList);
      }
      for (final domain in plan.domainsOf(route)) {
        rules.writeln('  - DOMAIN-SUFFIX,$domain,$label');
      }
    }
    rules.writeln('  - MATCH,$groupName');

    return '''
# Generated by MiliConfig for the Mihomo engine.
mixed-port: 7892
allow-lan: false
mode: rule
log-level: warning
ipv6: true
unified-delay: true
tcp-concurrent: true
profile:
  store-selected: true
$dns
proxy-providers:
$providers
proxy-groups:
$groups
rules:
$rules$tun$controller''';
  }

  /// JSON-style double quoting is valid YAML and protects URLs containing `#`, `:` etc.
  static String _yaml(String value) => jsonEncode(value);
}
