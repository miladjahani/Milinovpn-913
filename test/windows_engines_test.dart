import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/desktop/windows_engines.dart';
import 'package:mili_vpn/models/mihomo_profile.dart';
import 'package:mili_vpn/services/exit_location_service.dart';

void main() {
  group('torrc', () {
    test('serves the ports Xray expects and keeps Tor out of the TUN', () {
      final text = TorConfig.build(
        dataDir: r'C:\Mili\data',
        logFile: r'C:\Mili\tor.log',
        region: 'IR',
      );

      expect(text, contains(r'DataDirectory "C:\Mili\data"'));
      expect(text, contains('SocksPort 127.0.0.1:10829'));
      expect(text, contains('DNSPort 127.0.0.1:10830'));
      expect(text, contains('ControlPort 127.0.0.1:10831'));
      // Tor's relays reach Xray's tor-in inbound, so the TUN cannot loop Tor into itself.
      expect(text, contains('Socks5Proxy 127.0.0.1:10828'));
      expect(text, contains('ExitNodes {ir}'));
      expect(text, isNot(contains('UseBridges')));
      expect(text, isNot(contains('SocksPort 127.0.0.1:10829\nSocks5Proxy')));
    });

    test('adds the chosen bridges and lyrebird', () {
      final text = TorConfig.build(
        dataDir: r'C:\Mili\data',
        logFile: r'C:\Mili\tor.log',
        lyrebird: r'C:\Mili\lyrebird.exe',
        bridges: const ['obfs4 192.0.2.1:443 FINGERPRINT cert=abc'],
      );

      expect(text, contains('UseBridges 1'));
      expect(
        text,
        contains(
          r'ClientTransportPlugin meek_lite,obfs4,webtunnel exec C:\Mili\lyrebird.exe',
        ),
      );
      expect(text, contains('Bridge obfs4 192.0.2.1:443 FINGERPRINT cert=abc'));
    });

    test('direct and custom options follow the Android bridge choices', () {
      expect(TorConfig.bridges(option: 'direct'), isEmpty);
      expect(TorConfig.bridges(option: ''), isEmpty);
      expect(
        TorConfig.bridges(option: 'custom', custom: const ['obfs4 1.2.3.4:1 X']),
        ['obfs4 1.2.3.4:1 X'],
      );
      expect(
        () => TorConfig.bridges(option: 'custom'),
        throwsA(isA<WindowsEngineException>()),
      );
      expect(
        TorConfig.bridges(
          option: 'obfs4',
          builtIn: const {
            'obfs4': ['obfs4 192.0.2.2:443 Y'],
          },
        ),
        ['obfs4 192.0.2.2:443 Y'],
      );
    });

    test('snowflake via AMP drops the old rendezvous and sets the new one', () {
      final amp = TorConfig.bridges(
        option: 'snowflake-amp',
        builtIn: const {
          'snowflake': [
            'snowflake 192.0.2.3:1 FP url=https://old.example/ front=old.example',
          ],
        },
      );

      expect(amp, hasLength(1));
      expect(amp.single, contains('url=https://snowflake-broker.torproject.net/'));
      expect(amp.single, contains('ampcache=https://cdn.ampproject.org/'));
      expect(amp.single, isNot(contains('old.example')));
    });

    test('groups the bundled bridge list by transport', () {
      final grouped = TorConfig.groupBridges(const [
        'obfs4 192.0.2.1:1 A',
        'meek_lite 192.0.2.2:2 B',
        'snowflake 192.0.2.3:3 C',
      ]);

      expect(grouped.keys, containsAll(['obfs4', 'meek', 'snowflake']));
      expect(grouped['meek'], ['meek_lite 192.0.2.2:2 B']);
    });
  });

  group('xray tor-in', () {
    final base = <String, dynamic>{
      'inbounds': [
        {'tag': 'mixed-in', 'port': 10808, 'protocol': 'socks'},
      ],
      'routing': {
        'rules': [
          {'type': 'field', 'network': 'tcp,udp', 'outboundTag': 'proxy'},
        ],
      },
      'outbounds': [
        {'tag': 'proxy'},
        {'tag': 'direct'},
      ],
    };

    test('adds tor-in and sends it direct before every other rule', () {
      final out = WindowsEngines.withTorUpstream(base);
      final inbounds = (out['inbounds'] as List).cast<Map>();
      final torIn = inbounds.firstWhere((inbound) => inbound['tag'] == 'tor-in');
      expect(torIn['port'], WindowsEngines.torUpstreamPort);
      expect(torIn['protocol'], 'socks');

      final rules = (out['routing']['rules'] as List).cast<Map>();
      expect(rules.first['inboundTag'], ['tor-in']);
      expect(rules.first['outboundTag'], 'direct');
      expect(rules, hasLength(2));
    });

    test('is idempotent and leaves the source config untouched', () {
      final once = WindowsEngines.withTorUpstream(base);
      final twice = WindowsEngines.withTorUpstream(once);

      expect(
        (twice['inbounds'] as List).where((i) => i['tag'] == 'tor-in'),
        hasLength(1),
      );
      expect(
        (twice['routing']['rules'] as List)
            .where((r) => r['inboundTag'] is List && r['inboundTag'].contains('tor-in')),
        hasLength(1),
      );
      expect((base['inbounds'] as List), hasLength(1));
      expect((base['routing']['rules'] as List), hasLength(1));
    });
  });

  group('mihomo', () {
    final subscriptions = [
      const MihomoSubscription(id: 'a', name: 'A', url: 'https://example.com/sub'),
    ];

    test('the Android config keeps its TUN-free shape', () {
      final yaml = MihomoConfigBuilder.build(subscriptions);
      expect(yaml, contains('mixed-port: 7892'));
      expect(yaml, isNot(contains('tun:')));
      expect(yaml, isNot(contains('dns-hijack')));
    });

    test('the Windows config owns the adapter like NekoBox and Throne', () {
      final yaml = MihomoConfigBuilder.build(
        subscriptions,
        desktopTun: true,
      );

      expect(yaml, contains('device: MiliMihomo'));
      expect(yaml, contains('auto-route: true'));
      expect(yaml, contains('strict-route: true'));
      expect(yaml, contains('dns-hijack'));
      expect(yaml, contains('enhanced-mode: fake-ip'));
      expect(yaml, contains('external-controller: 127.0.0.1:9090'));
      expect(yaml, contains('https://example.com/sub'));
    });
  });

  test('the bundled Proton catalog covers the whole world', () {
    final raw = File(
      'assets/proton/proton_locations.json',
    ).readAsStringSync();
    final locations = parseProtonLocations(raw);
    final countries = locations.map((l) => l.country).toSet();

    expect(locations.length, greaterThan(700));
    expect(countries.length, greaterThan(140));
    expect(locations.every((l) => l.publicKey.isNotEmpty), isTrue);
    expect(
      locations.map((l) => l.hostname).toSet(),
      hasLength(locations.length),
    );
  });
}
