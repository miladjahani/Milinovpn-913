import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../platform_support.dart';
import 'mihomo_channel.dart';

/// What a subscription says about itself: the bytes used and left, and when it
/// ends. Mihomo's HTTP provider sends this in the `subscription-userinfo`
/// response header on every download.
class MihomoProviderInfo {
  final int upload;
  final int download;
  final int total;
  final int expire; // epoch seconds; 0 when the provider gives none
  final String? error;

  const MihomoProviderInfo({
    this.upload = 0,
    this.download = 0,
    this.total = 0,
    this.expire = 0,
    this.error,
  });

  bool get ok => error == null;

  int get used => upload + download;

  /// Used share of the plan, 0 to 1; null when the plan has no limit.
  double? get fraction => total <= 0 ? null : (used / total).clamp(0.0, 1.0);

  int get remaining => total <= 0 ? 0 : (total - used).clamp(0, total);

  DateTime? get expiresAt =>
      expire <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(expire * 1000);

  /// Whole days until [expiresAt]; negative when it already ended.
  int? get daysLeft {
    final at = expiresAt;
    if (at == null) return null;
    return at.difference(DateTime.now()).inDays;
  }

  /// Parses `upload=1; download=2; total=3; expire=1700000000`.
  static MihomoProviderInfo? parseHeader(String? header) {
    if (header == null || header.trim().isEmpty) return null;
    final values = <String, int>{};
    for (final part in header.split(';')) {
      final index = part.indexOf('=');
      if (index <= 0) continue;
      final key = part.substring(0, index).trim().toLowerCase();
      final value = int.tryParse(part.substring(index + 1).trim());
      if (value != null) values[key] = value;
    }
    if (!values.containsKey('total') &&
        !values.containsKey('upload') &&
        !values.containsKey('download')) {
      return null;
    }
    return MihomoProviderInfo(
      upload: values['upload'] ?? 0,
      download: values['download'] ?? 0,
      total: values['total'] ?? 0,
      expire: values['expire'] ?? 0,
    );
  }

  factory MihomoProviderInfo.fromJson(Map<String, dynamic> json) =>
      MihomoProviderInfo(
        upload: (json['upload'] as num?)?.toInt() ?? 0,
        download: (json['download'] as num?)?.toInt() ?? 0,
        total: (json['total'] as num?)?.toInt() ?? 0,
        expire: (json['expire'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
    'upload': upload,
    'download': download,
    'total': total,
    'expire': expire,
  };

  static Map<String, MihomoProviderInfo> decodeMap(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.value is Map)
            '${entry.key}': MihomoProviderInfo.fromJson(
              Map<String, dynamic>.from(entry.value as Map),
            ),
      };
    } catch (_) {
      return const {};
    }
  }

  static String encodeMap(Map<String, MihomoProviderInfo> items) => jsonEncode({
    for (final entry in items.entries) entry.key: entry.value.toJson(),
  });
}

/// One node of a route group, with the delay the core last measured.
class MihomoNodeInfo {
  final String name;
  final int? delay;

  const MihomoNodeInfo(this.name, this.delay);

  bool get alive => delay != null && delay! > 0;

  /// "—", "1.2 s" or "84 ms".
  String get delayLabel => delay == null || delay! <= 0
      ? '—'
      : delay! >= 1000
      ? '${(delay! / 1000).toStringAsFixed(1)} s'
      : '$delay ms';
}

/// A route group as the running core reports it: its nodes and chosen node.
class MihomoGroupInfo {
  final String name;
  final String? now;
  final List<MihomoNodeInfo> nodes;
  final bool isSelector;

  const MihomoGroupInfo({
    required this.name,
    required this.now,
    required this.nodes,
    this.isSelector = true,
  });

  /// The group as the app writes it (`MILI-AI`).
  static String nameFor(String routeId) =>
      routeId == 'global' ? 'MILI' : 'MILI-${routeId.toUpperCase()}';

  static List<MihomoGroupInfo> parse(String raw) {
    if (raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const [];
      final source = decoded['proxies'] is Map
          ? Map<String, dynamic>.from(decoded['proxies'] as Map)
          : Map<String, dynamic>.from(decoded);
      final delays = <String, int?>{};
      for (final entry in source.entries) {
        final value = entry.value;
        if (value is! Map) continue;
        final history = value['history'];
        int? delay;
        if (history is List && history.isNotEmpty) {
          final last = history.last;
          if (last is Map) delay = (last['delay'] as num?)?.toInt();
        }
        delays['${entry.key}'] = delay;
      }
      final groups = <MihomoGroupInfo>[];
      for (final entry in source.entries) {
        final value = entry.value;
        if (value is! Map) continue;
        final all = value['all'];
        if (all is! List) continue;
        // Keep a sane ceiling so a huge provider cannot freeze the UI thread.
        final nodes = <MihomoNodeInfo>[];
        for (final node in all) {
          final name = '$node'.trim();
          if (name.isEmpty) continue;
          if (nodes.length >= 500) break;
          nodes.add(MihomoNodeInfo(name, delays[name]));
        }
        groups.add(
          MihomoGroupInfo(
            name: '${entry.key}',
            now: value['now']?.toString(),
            nodes: nodes,
            isSelector: '${value['type'] ?? ''}'.toLowerCase().contains('selector'),
          ),
        );
      }
      return groups;
    } catch (_) {
      return const [];
    }
  }
}


/// A bounded, privacy-safe diagnosis of a subscription HTTP response.
class MihomoSubscriptionDiagnosis {
  final bool usable;
  final String code;
  final String message;
  final int? httpStatus;
  final String? contentType;

  const MihomoSubscriptionDiagnosis({
    required this.usable,
    required this.code,
    required this.message,
    this.httpStatus,
    this.contentType,
  });

  /// Classifies response shape without retaining or exposing its body or URL.
  static MihomoSubscriptionDiagnosis inspect({
    required int statusCode,
    required Map<String, String> headers,
    required String body,
  }) {
    final contentType = headers['content-type'] ?? headers['Content-Type'];
    MihomoSubscriptionDiagnosis result(
      bool ok, String code, String message) => MihomoSubscriptionDiagnosis(
        usable: ok, code: code, message: message,
        httpStatus: statusCode, contentType: contentType,
      );
    if (statusCode == 401) return result(false, 'unauthorized', 'Subscription rejected the credentials (HTTP 401). Check the token or account.');
    if (statusCode == 403) return result(false, 'forbidden', 'Server denied access (HTTP 403). Check subscription permissions or server protection rules.');
    if (statusCode == 404) return result(false, 'not_found', 'Subscription endpoint was not found (HTTP 404). Check the URL path.');
    if (statusCode == 429) return result(false, 'rate_limited', 'Server rate-limited this request (HTTP 429). Wait before retrying.');
    if (statusCode >= 500) return result(false, 'server_error', 'Subscription server failed (HTTP $statusCode). Try again later.');
    if (statusCode < 200 || statusCode >= 300) return result(false, 'http_error', 'Subscription request failed (HTTP $statusCode).');
    final text = body.replaceFirst(RegExp(r'^\uFEFF'), '').trim();
    if (text.isEmpty) return result(false, 'empty', 'Server returned an empty subscription.');
    final lower = text.toLowerCase();
    if (lower.startsWith('<!doctype html') || lower.startsWith('<html') ||
        lower.contains('<title>just a moment') ||
        lower.contains('cf-chl-') || lower.contains('cloudflare ray id')) {
      return result(false, 'html_challenge', 'Server returned an HTML page or Cloudflare challenge instead of a subscription.');
    }
    if (lower.startsWith('{') || lower.startsWith('[')) {
      return result(false, 'json_response', 'Server returned JSON, not a Clash/Mihomo YAML provider.');
    }
    final lines = text.split(RegExp(r'\r?\n')).map((e) => e.trim()).where((e) => e.isNotEmpty && !e.startsWith('#')).toList();
    final yamlLike = RegExp(r'^(proxies|proxy-groups|rules|payload)\s*:', multiLine: true).hasMatch(text);
    if (yamlLike) {
      final hasProxyData = RegExp(r'^\s*(proxies|proxy-groups)\s*:', multiLine: true).hasMatch(text);
      if (!hasProxyData) return result(false, 'yaml_incomplete', 'YAML was returned, but it contains no proxies or proxy groups.');
      return result(true, 'clash_yaml', 'Clash/Mihomo YAML detected. The response has a recognizable provider structure.');
    }
    final uriLines = lines.where((line) => RegExp(r'^(vmess|vless|trojan|ss|ssr|socks|http|https)://', caseSensitive: false).hasMatch(line)).length;
    if (uriLines > 0) return result(false, 'uri_subscription', 'Proxy URI links were detected ($uriLines entries), not Clash YAML. Convert the subscription to Clash YAML or use a compatible converter.');
    final compact = text.replaceAll(RegExp(r'\s+'), '');
    if (compact.length >= 24 && RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(compact)) {
      try {
        final normalized = base64.normalize(compact.replaceAll('-', '+').replaceAll('_', '/'));
        final decoded = utf8.decode(base64.decode(normalized), allowMalformed: true).trim();
        if (decoded.isNotEmpty && decoded != text) {
          final decodedLines = decoded.split(RegExp(r'\r?\n')).map((e) => e.trim()).where((e) => e.isNotEmpty);
          if (decodedLines.any((line) => RegExp(r'^(vmess|vless|trojan|ss|ssr|socks|http|https)://', caseSensitive: false).hasMatch(line))) {
            return result(false, 'base64_uri_subscription', 'Base64-encoded proxy links were detected, not Clash YAML. Convert them to Clash YAML before using this provider.');
          }
          if (RegExp(r'^(proxies|proxy-groups)\s*:', multiLine: true).hasMatch(decoded)) {
            return result(true, 'base64_clash_yaml', 'Base64-encoded Clash YAML detected.');
          }
        }
      } catch (_) {
        // Fall through to the generic unrecognized response.
      }
    }
    return result(false, 'unknown_format', 'Response is not recognizable as Clash/Mihomo YAML, URI links, or supported Base64 content.');
  }
}

/// Reads and steers the running mihomo core.
///
/// Android asks the bundled library through [MihomoChannel]; the Windows build
/// talks to the same core over its loopback API at `127.0.0.1:9090`, which the
/// config enables only for the whole-system (TUN) mode.
class MihomoController {
  const MihomoController._();

  static const controllerBase = 'http://127.0.0.1:9090';
  static const testUrl = 'https://www.gstatic.com/generate_204';

  /// Per-process secret injected into desktop Mihomo config.
  static String? secret;

  static Map<String, String> get _authHeaders => {
    if (secret != null && secret!.isNotEmpty) 'Authorization': 'Bearer ${secret!}',
  };

  static bool get isSupported => isAndroidPlatform || isDesktopPlatform;

  static bool get _usesChannel => isAndroidPlatform;

  /// Every group the core holds, or an empty list when it is not running.
  static Future<List<MihomoGroupInfo>> groups() async {
    try {
      if (_usesChannel) {
        // The core downloads its providers after setup; the first read can be
        // empty, so retry a few times instead of showing "no nodes" forever.
        for (var attempt = 0; attempt < 4; attempt++) {
          final parsed = MihomoGroupInfo.parse(await MihomoChannel.proxies());
          if (parsed.isNotEmpty && parsed.any((g) => g.nodes.isNotEmpty)) {
            return parsed;
          }
          if (attempt < 3) await Future.delayed(const Duration(milliseconds: 1200));
        }
        return MihomoGroupInfo.parse(await MihomoChannel.proxies());
      }
      final response = await http
          .get(Uri.parse('$controllerBase/proxies'), headers: _authHeaders)
          .timeout(const Duration(seconds: 4));
      if (response.statusCode != 200) return const [];
      return MihomoGroupInfo.parse(response.body);
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> select(String group, String node) async {
    try {
      if (_usesChannel) {
        await MihomoChannel.select(node, group: group);
        return true;
      }
      final response = await http
          .put(
            Uri.parse('$controllerBase/proxies/${Uri.encodeComponent(group)}'),
            headers: {'Content-Type': 'application/json', ..._authHeaders},
            body: jsonEncode({'name': node}),
          )
          .timeout(const Duration(seconds: 6));
      return response.statusCode == 204 || response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// A node name that can actually carry proxy traffic. Never select DIRECT,
  /// REJECT or other policy adapters as a subscription exit.
  static bool isUsableExitName(String name) {
    final normalized = name.trim().toUpperCase();
    return normalized.isNotEmpty &&
        !const {'DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', 'COMPATIBLE'}.contains(normalized);
  }

  /// Waits for the global selector's provider nodes, actively probes them, and
  /// selects a responsive exit before Android reports the Mihomo session ready.
  /// This is deliberately separate from TUN creation: a TUN alone proves no
  /// subscription traffic can pass.
  static Future<void> verifyAndroidRouteReady({
    Duration timeout = const Duration(seconds: 45),
    Duration pollInterval = const Duration(milliseconds: 900),
  }) async {
    final deadline = DateTime.now().add(timeout);
    const groupName = 'MILI';
    while (DateTime.now().isBefore(deadline)) {
      final current = await groups();
      MihomoGroupInfo? global;
      for (final group in current) {
        if (group.name == groupName) { global = group; break; }
      }
      if (global != null && global.nodes.any((node) => isUsableExitName(node.name))) {
        final tested = await testGroup(groupName);
        MihomoGroupInfo? testedGlobal;
        for (final group in tested) {
          if (group.name == groupName) { testedGlobal = group; break; }
        }
        if (testedGlobal != null) {
          final healthy = testedGlobal.nodes.where((node) =>
              isUsableExitName(node.name) && node.alive).toList();
          if (healthy.isNotEmpty) {
            final selected = healthy.first;
            if (testedGlobal.now != selected.name &&
                !await select(groupName, selected.name)) {
              throw StateError('Mihomo found a healthy subscription node but could not select it.');
            }
            final confirmed = await groups();
            MihomoGroupInfo? finalGlobal;
            for (final group in confirmed) {
              if (group.name == groupName) { finalGlobal = group; break; }
            }
            if (finalGlobal?.now == selected.name) return;
          }
        }
      }
      await Future.delayed(pollInterval);
    }
    throw TimeoutException(
      'Mihomo tunnel started, but no responsive subscription node was available. Check the subscription format, provider download and node reachability.',
      timeout,
    );
  }

  /// Measures every node of [group] and returns the fresh list.
  static Future<List<MihomoGroupInfo>> testGroup(String group) async {
    try {
      if (_usesChannel) {
        await MihomoChannel.testGroups([group], url: testUrl);
      } else {
        await http
            .get(
              Uri.parse(
                '$controllerBase/group/${Uri.encodeComponent(group)}/delay'
                '?url=${Uri.encodeComponent(testUrl)}&timeout=5000',
              ),
              headers: _authHeaders,
            )
            .timeout(const Duration(seconds: 25));
      }
    } catch (_) {
      // A failed test leaves the old delays in place.
    }
    return groups();
  }

  /// Downloads a subscription once and explains the actual response format.
  /// The response body is used only in memory and is never logged or persisted.
  static Future<MihomoSubscriptionDiagnosis> diagnoseSubscription(
    String url, { http.Client? client }
  ) async {
    final own = client == null;
    final httpClient = client ?? http.Client();
    try {
      final response = await httpClient.get(
        Uri.parse(url),
        headers: const {'User-Agent': 'MiliConfig/2.13', 'Accept': 'application/yaml, text/yaml, text/plain, */*'},
      ).timeout(const Duration(seconds: 20));
      if (response.bodyBytes.length > 2 * 1024 * 1024) {
        return const MihomoSubscriptionDiagnosis(usable: false, code: 'too_large', message: 'Subscription response exceeds the 2 MiB safety limit.');
      }
      return MihomoSubscriptionDiagnosis.inspect(
        statusCode: response.statusCode,
        headers: response.headers,
        body: utf8.decode(response.bodyBytes, allowMalformed: true),
      );
    } on TimeoutException {
      return const MihomoSubscriptionDiagnosis(usable: false, code: 'timeout', message: 'Subscription server did not respond within 20 seconds.');
    } on FormatException {
      return const MihomoSubscriptionDiagnosis(usable: false, code: 'invalid_url', message: 'Subscription URL is malformed.');
    } catch (_) {
      return const MihomoSubscriptionDiagnosis(usable: false, code: 'network_error', message: 'Could not reach the subscription server. Check network access and try again.');
    } finally {
      if (own) httpClient.close();
    }
  }

  /// Reads the size and expiry a subscription reports about itself.
  static Future<MihomoProviderInfo> subscriptionInfo(
    String url, {
    http.Client? client,
  }) async {
    final own = client == null;
    final httpClient = client ?? http.Client();
    try {
      // A HEAD request is enough; some panels only answer GET, so ask for one byte.
      final response = await httpClient
          .get(
            Uri.parse(url),
            headers: const {'Range': 'bytes=0-0', 'User-Agent': 'MiliConfig/2.13'},
          )
          .timeout(const Duration(seconds: 15));
      final header = response.headers['subscription-userinfo'];
      final parsed = MihomoProviderInfo.parseHeader(header);
      if (parsed != null) return parsed;
      return MihomoProviderInfo(
        error: 'The panel sent no usage or expiry (HTTP ${response.statusCode}).',
      );
    } catch (e) {
      return MihomoProviderInfo(error: '$e');
    } finally {
      if (own) httpClient.close();
    }
  }
}
