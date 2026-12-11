import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/services/mihomo_controller.dart';

void main() {
  test('the subscription header gives used, total and expiry', () {
    final info = MihomoProviderInfo.parseHeader(
      'upload=1073741824; download=3221225472; total=107374182400; expire=1800000000',
    );
    expect(info, isNotNull);
    expect(info!.used, 4 * 1024 * 1024 * 1024);
    expect(info.total, 100 * 1024 * 1024 * 1024);
    expect(info.fraction, closeTo(0.04, 0.001));
    expect(info.expiresAt, isNotNull);
  });

  test('a header without numbers is ignored', () {
    expect(MihomoProviderInfo.parseHeader(null), isNull);
    expect(MihomoProviderInfo.parseHeader(''), isNull);
    expect(MihomoProviderInfo.parseHeader('Profile-Update-Interval=12'), isNull);
  });

  test('stored provider info round-trips', () {
    const info = MihomoProviderInfo(upload: 1, download: 2, total: 10);
    final decoded = MihomoProviderInfo.decodeMap(
      MihomoProviderInfo.encodeMap({'https://a': info}),
    );
    expect(decoded['https://a']?.total, 10);
    expect(decoded['https://a']?.remaining, 7);
    expect(MihomoProviderInfo.decodeMap('boom'), isEmpty);
  });

  test('group parsing reads nodes, the chosen node and delays', () {
    const raw = '''
{"proxies":{
 "MILI-AI":{"type":"Selector","now":"Tokyo","all":["Tokyo","Frankfurt"]},
 "MILI":{"type":"Selector","now":"DIRECT","all":["DIRECT","Tokyo"]},
 "Tokyo":{"type":"Shadowsocks","history":[{"time":"t","delay":84}]},
 "Frankfurt":{"type":"Vmess","history":[{"time":"t","delay":0}]}
}}''';
    final groups = MihomoGroupInfo.parse(raw);
    final ai = groups.firstWhere((g) => g.name == 'MILI-AI');
    expect(ai.now, 'Tokyo');
    expect(ai.nodes.map((n) => n.name), ['Tokyo', 'Frankfurt']);
    expect(ai.nodes.first.delayLabel, '84 ms');
    expect(ai.nodes.last.delayLabel, '—');
    expect(ai.isSelector, isTrue);
    expect(MihomoGroupInfo.parse(''), isEmpty);
    expect(MihomoGroupInfo.nameFor('ai'), 'MILI-AI');
    expect(MihomoGroupInfo.nameFor('global'), 'MILI');
  });
}
