import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/desktop/desktop_tunnel.dart';

void main() {
  // Point this at an Xray-core binary to run the tunnel tests:
  //   MILICONFIG_TEST_XRAY=/path/to/xray flutter test test/desktop_tunnel_test.dart
  final core = Platform.environment['MILICONFIG_TEST_XRAY'];

  Map<String, dynamic> androidConfig() => <String, dynamic>{
    'inbounds': [
      {
        'tag': 'tun',
        'protocol': 'tun',
        'settings': {'name': 'xray0', 'MTU': 1500},
        'sniffing': {
          'enabled': true,
          'destOverride': ['http', 'tls', 'quic', 'fakedns'],
          'routeOnly': true,
        },
      },
      {
        'tag': 'mixed-in',
        'listen': '127.0.0.1',
        'port': 10808,
        'protocol': 'mixed',
        'settings': {'auth': 'noauth', 'udp': true},
      },
    ],
    'outbounds': [
      {'protocol': 'freedom', 'tag': 'direct'},
    ],
    'routing': {
      'rules': [
        {'inboundTag': ['tun', 'mixed-in'], 'port': 53, 'outboundTag': 'dns-out'},
      ],
    },
  };

  group('desktop tunnel config', () {
    test('replaces the Android TUN inbound with the whole-system one', () {
      final config = androidConfig();
      final tunneled = DesktopTunnel.tunnelConfig(
        config,
        tun: const DesktopTun(windows: true),
      );
      final inbounds = (tunneled['inbounds'] as List).cast<Map>();

      final tun = inbounds.where((i) => i['protocol'] == 'tun').toList();
      expect(tun, hasLength(1));
      final settings = tun.single['settings'] as Map<String, dynamic>;
      expect(settings['name'], 'MiliConfig');
      // Routes for every address: no traffic can escape the interface.
      expect(settings['autoSystemRoutingTable'], ['0.0.0.0/0', '::/0']);
      // The core's own connection to the server must not be routed back in.
      expect(settings['autoOutboundsInterface'], 'auto');
      // Windows sends name queries per interface, so DNS would leak without this.
      expect(settings['autoSystemWfpBlockLeak'], ['dns', 'misconfigtun']);
      expect(settings['dns'], [DesktopTun.dns]);
      expect(settings['gateway'], [DesktopTun.gateway]);

      // The proxy inbound the app itself uses is still there.
      expect(inbounds.where((i) => i['tag'] == 'mixed-in'), hasLength(1));
      // The caller's config is left as it was.
      expect(config['inbounds'] as List, hasLength(2));
      expect((config['inbounds'] as List).first['protocol'], 'tun');
    });

    test('a Linux TUN takes the resolver over or leaves it alone', () {
      const takeover =
          DesktopTun(windows: false, systemDns: true);
      final takeoverSettings = takeover.inbound['settings'] as Map;
      expect(takeoverSettings['autoSystemDnsToGateway'], isTrue);
      // Windows-only keys would be rejected or ignored elsewhere.
      expect(takeoverSettings.containsKey('autoSystemWfpBlockLeak'), isFalse);
      expect(takeoverSettings.containsKey('dns'), isFalse);

      const routesOnly = DesktopTun(windows: false);
      final routesOnlySettings = routesOnly.inbound['settings'] as Map;
      expect(routesOnlySettings.containsKey('autoSystemDnsToGateway'), isFalse);
    });

    test('the proxy-only config has no TUN inbound', () {
      final tunneled = DesktopTunnel.tunnelConfig(androidConfig());
      final inbounds = (tunneled['inbounds'] as List).cast<Map>();
      expect(inbounds.where((i) => i['protocol'] == 'tun'), isEmpty);
      expect(inbounds, hasLength(1));
      expect(inbounds.single['tag'], 'mixed-in');
    });

    test('keeps everything else the config builder made', () {
      final config = androidConfig()
        ..['log'] = {'loglevel': 'warning'}
        ..['dns'] = {
          'servers': ['1.1.1.1'],
        };
      final tunneled = DesktopTunnel.tunnelConfig(
        config,
        tun: const DesktopTun(windows: true),
      );
      expect(tunneled['dns'], config['dns']);
      expect(tunneled['outbounds'], config['outbounds']);
      expect(tunneled['routing'], config['routing']);
      expect(tunneled['log'], config['log']);
    });

    test('keeps the sniffing the Android TUN asked for', () {
      final sniffing = DesktopTunnel.sniffingFrom(androidConfig());
      expect(sniffing['destOverride'], ['http', 'tls', 'quic', 'fakedns']);
      expect(
        const DesktopTun(windows: true, sniffing: {})
            .inbound
            .containsKey('sniffing'),
        isFalse,
      );
    });
  });

  group('desktop tunnel process', () {
    test(
      'runs the core and carries traffic through its proxy',
      () async {
        DesktopTunnel.corePathOverride = core;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) {
          request.response
            ..write('through-the-tunnel')
            ..close();
        });
        final tunnel = DesktopTunnel();
        addTearDown(() async {
          await tunnel.stop();
          await server.close(force: true);
        });

        // Proxy-only keeps the test off the network interface.
        final mode = await tunnel.start(
          <String, dynamic>{
            'log': {'loglevel': 'warning'},
            'inbounds': [
              {
                'tag': 'mixed-in',
                'listen': '127.0.0.1',
                'port': DesktopTunnel.proxyPort,
                'protocol': 'mixed',
                'settings': {'auth': 'noauth', 'udp': true},
              },
            ],
            'outbounds': [
              {'protocol': 'freedom'},
            ],
          },
          wholeSystem: false,
        );
        expect(mode, TunnelMode.systemProxy);
        expect(tunnel.isRunning, isTrue);
        expect(tunnel.isWholeSystem, isFalse);

        final client = HttpClient();
        client.findProxy =
            (_) => 'PROXY 127.0.0.1:${DesktopTunnel.proxyPort}';
        final response = await (await client
                .getUrl(Uri.parse('http://127.0.0.1:${server.port}/')))
            .close();
        final body = await response.transform(utf8.decoder).join();
        client.close();
        expect(response.statusCode, 200);
        expect(body, 'through-the-tunnel');

        await tunnel.stop();
        expect(tunnel.isRunning, isFalse);
        expect(tunnel.mode, TunnelMode.off);
      },
      skip: core == null
          ? 'Set MILICONFIG_TEST_XRAY to an Xray-core binary to run this test'
          : null,
    );

    test(
      'falls back to the proxy when the interface cannot be created',
      () async {
        // Root can create the interface, so this test only runs unprivileged.
        if (Platform.isWindows) return;
        final id = Process.runSync('id', ['-u']);
        if ('${id.stdout}'.trim() == '0') return;

        DesktopTunnel.corePathOverride = core;
        final tunnel = DesktopTunnel();
        addTearDown(tunnel.stop);
        final mode = await tunnel.start(<String, dynamic>{
          'log': {'loglevel': 'warning'},
          'inbounds': [
            {
              'tag': 'mixed-in',
              'listen': '127.0.0.1',
              'port': DesktopTunnel.proxyPort,
              'protocol': 'mixed',
              'settings': {'auth': 'noauth', 'udp': true},
            },
          ],
          'outbounds': [
            {'protocol': 'freedom'},
          ],
        });
        // The TUN is refused without administrator/root; Connect still works.
        expect(mode, TunnelMode.systemProxy);
        expect(tunnel.isRunning, isTrue);
        expect(tunnel.note, contains('Whole-system tunnel unavailable'));
      },
      skip: core == null
          ? 'Set MILICONFIG_TEST_XRAY to an Xray-core binary to run this test'
          : null,
    );
  });
}
