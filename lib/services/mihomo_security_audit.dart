import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'mihomo_probe_route.dart';

/// Privacy-conscious security diagnostics routed only through Mihomo's loopback proxy.
/// A successful result is evidence about the proxy path, not a proof that no other
/// application or OS resolver can ever leak traffic outside Android's VPN policy.
class MihomoSecurityAuditResult {
  final String? ipv4Exit;
  final String? ipv6Exit;
  final bool dnsOverHttpsOk;
  final bool httpsTlsOk;
  final String? errorCode;

  const MihomoSecurityAuditResult({
    required this.ipv4Exit,
    required this.ipv6Exit,
    required this.dnsOverHttpsOk,
    required this.httpsTlsOk,
    required this.errorCode,
  });

  bool get passed => ipv4Exit != null && dnsOverHttpsOk && httpsTlsOk;
  bool get ipv6Available => ipv6Exit != null;

  String get scopeNotice =>
      'Checks are forced through Mihomo 127.0.0.1:${MihomoProbeRoute.mixedPort}. '
      'An unavailable IPv6 exit is not itself a leak. This audit cannot prove '
      'system-wide DNS leak freedom or inspect traffic from other applications.';
}

class MihomoSecurityAudit {
  const MihomoSecurityAudit._();

  static Future<MihomoSecurityAuditResult> run({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    String? ipv4;
    String? ipv6;
    var dohOk = false;
    var tlsOk = false;
    String? error;

    ipv4 = await _readIp('https://api4.ipify.org', timeout);
    if (ipv4 == null) error = 'ipv4_probe_failed';

    // IPv6 is optional: some proxy exits intentionally have no IPv6 route.
    ipv6 = await _readIp('https://api6.ipify.org', timeout);

    final client = _client(timeout);
    try {
      final uri = Uri.https('cloudflare-dns.com', '/dns-query', {
        'name': 'example.com',
        'type': 'A',
      });
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
      final response = await request.close().timeout(timeout);
      final body = await utf8.decoder.bind(response).join().timeout(timeout);
      if (response.statusCode == HttpStatus.ok) {
        final json = jsonDecode(body);
        dohOk = json is Map && json['Status'] == 0 &&
            json['Answer'] is List &&
            (json['Answer'] as List).isNotEmpty;
      }
      if (!dohOk) error ??= 'doh_probe_failed';
    } on TimeoutException {
      error ??= 'doh_timeout';
    } on HandshakeException {
      error ??= 'doh_tls_failed';
    } on SocketException {
      error ??= 'doh_network_failed';
    } catch (_) {
      error ??= 'doh_invalid_response';
    } finally {
      client.close(force: true);
    }

    // The HTTPS IP endpoints also exercise TLS certificate validation.
    tlsOk = ipv4 != null;
    if (!tlsOk) error ??= 'https_tls_or_ipv4_failed';
    return MihomoSecurityAuditResult(
      ipv4Exit: ipv4,
      ipv6Exit: ipv6,
      dnsOverHttpsOk: dohOk,
      httpsTlsOk: tlsOk,
      errorCode: error,
    );
  }

  static HttpClient _client(Duration timeout) => HttpClient()
    ..connectionTimeout = timeout
    ..findProxy = (_) => MihomoProbeRoute.directive;

  static Future<String?> _readIp(String url, Duration timeout) async {
    final client = _client(timeout);
    try {
      final request = await client.getUrl(Uri.parse(url)).timeout(timeout);
      request.followRedirects = false;
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) return null;
      final value = (await utf8.decoder.bind(response).join().timeout(timeout)).trim();
      final address = InternetAddress.tryParse(value);
      if (address == null || !isGloballyRoutableAddress(address)) return null;
      return address.address;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Rejects private, loopback, link-local, multicast, documentation and reserved IPs.
  static bool isGloballyRoutableAddress(InternetAddress address) {
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      if (bytes.length != 4) return false;
      final a = bytes[0], b = bytes[1], c = bytes[2];
      if (a == 0 || a == 10 || a == 127 || a >= 224) return false;
      if (a == 100 && b >= 64 && b <= 127) return false;
      if (a == 169 && b == 254) return false;
      if (a == 172 && b >= 16 && b <= 31) return false;
      if (a == 192 && b == 168) return false;
      if (a == 192 && b == 0 && (c == 0 || c == 2)) return false;
      if (a == 198 && (b == 18 || b == 19 || b == 51)) return false;
      if (a == 203 && b == 0 && c == 113) return false;
      return true;
    }
    if (bytes.length != 16) return false;
    // Global unicast currently occupies 2000::/3. Reject ULA, link-local,
    // loopback, multicast, unspecified, IPv4-mapped and documentation ranges.
    if ((bytes[0] & 0xE0) != 0x20) return false;
    if (bytes[0] == 0x20 && bytes[1] == 0x01 &&
        bytes[2] == 0x0D && bytes[3] == 0xB8) {
      return false; // 2001:db8::/32
    }
    return true;
  }
}
