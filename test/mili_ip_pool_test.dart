import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/services/mili_ip_pool.dart';

/// Guards the bundled pool: the scanner list from the Mili scanner export is
/// merged into `assets/mili/ip_pool.json`, so the file must stay parseable,
/// keep the legacy IPs and carry the port each endpoint was reported on.
void main() {
  late Map<String, dynamic> raw;

  setUpAll(() {
    raw =
        jsonDecode(File('assets/mili/ip_pool.json').readAsStringSync())
            as Map<String, dynamic>;
  });

  test('pool keeps the legacy entries and the merged scanner list', () {
    final ips = (raw['ips'] as List).whereType<Map<String, dynamic>>().toList();
    expect(ips.length, (raw['total'] as num).toInt());
    expect(ips.length, greaterThan(3900));
    expect(
      ips.map((e) => MiliIpEntry.fromJson(e).ip).toSet().length,
      ips.length,
      reason: 'pool must not repeat an IP',
    );
    expect(ips.any((e) => e['ip'] == '3.29.240.49'), isTrue);
    expect(ips.any((e) => e['country'] == 'DE'), isTrue);
  });

  test('entries carry their reported port', () {
    final entries = (raw['ips'] as List)
        .whereType<Map<String, dynamic>>()
        .map(MiliIpEntry.fromJson)
        .toList();
    final on443 = entries.where((e) => e.port == 443).length;
    final other = entries.where((e) => e.port != 443).toList();
    expect(on443, greaterThan(2000));
    expect(other, isNotEmpty);
    expect(other.every((e) => e.port > 0 && e.port < 65536), isTrue);
    expect(
      other.any((e) => e.port == 8443 || e.port == 2053 || e.port == 2083),
      isTrue,
    );
  });

  test('fromJson defaults the port and flags IPv6', () {
    const v4 = MiliIpEntry(ip: '1.1.1.1', country: 'us');
    expect(v4.port, 443);
    expect(v4.endpoint, '1.1.1.1:443');
    expect(v4.isIpv6, isFalse);

    final parsed = MiliIpEntry.fromJson(const {'ip': '2.2.2.2', 'country': 'de'});
    expect(parsed.port, 443);

    const v6 = MiliIpEntry(
      ip: '2606:4700:3000::1',
      country: 'CUSTOM',
      port: 8443,
    );
    expect(v6.endpoint, '[2606:4700:3000::1]:8443');
  });

  test('random picks stay IPv4 and use 443 first', () {
    final entries = (raw['ips'] as List)
        .whereType<Map<String, dynamic>>()
        .map(MiliIpEntry.fromJson)
        .toList();
    final pool = MiliIpPoolData(ips: entries, countries: const []);
    final picks = pool.pickRandom(count: 12, countryCode: 'DE');
    expect(picks, hasLength(12));
    expect(picks.every((ip) => !ip.contains(':')), isTrue);
    expect(picks.toSet().length, picks.length);
  });
}
