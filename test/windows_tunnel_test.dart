import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/desktop/desktop_tunnel.dart';
import 'package:mili_vpn/desktop/windows_tunnel.dart';

void main() {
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

  group('Windows TUN inbound', () {
    test('routes both address families into the adapter and blocks leaks', () {
      final inbound = WindowsTunnel.inbound();
      final settings = inbound['settings'] as Map<String, dynamic>;

      expect(inbound['tag'], 'tun');
      expect(inbound['protocol'], 'tun');
      expect(settings['name'], WindowsTunnel.adapterName);
      expect(settings['mtu'], WindowsTunnel.mtu);
      expect(settings['gateway'], [WindowsTunnel.gateway]);
      expect(settings['dns'], [WindowsTunnel.dns]);
      // Every address family goes into the adapter.
      expect(settings['autoSystemRoutingTable'], ['0.0.0.0/0', '::/0']);
      // The core's own connection to the server must not re-enter the tunnel.
      expect(settings['autoOutboundsInterface'], 'auto');
      // Windows sends name queries per interface; WFP has to keep them inside.
      expect(settings['autoSystemWfpBlockLeak'], ['dns', 'misconfigtun']);
      expect(inbound.containsKey('sniffing'), isFalse);
    });

    test('keeps the sniffing the Android config asked for', () {
      final inbound = WindowsTunnel.inbound(
        sniffing: {
          'enabled': true,
          'destOverride': ['http', 'tls', 'fakedns'],
        },
      );
      expect(inbound['sniffing'], {
        'enabled': true,
        'destOverride': ['http', 'tls', 'fakedns'],
      });
    });

    test('replaces the Android TUN inbound and leaves the rest alone', () {
      final config = androidConfig();
      final tunneled = DesktopTunnel.tunnelConfig(
        config,
        tunInbound: WindowsTunnel.inbound(
          sniffing: DesktopTunnel.sniffingFrom(config),
        ),
      );
      final inbounds = (tunneled['inbounds'] as List).cast<Map>();

      final tun = inbounds.where((i) => i['protocol'] == 'tun').toList();
      expect(tun, hasLength(1));
      expect((tun.single['settings'] as Map)['name'], WindowsTunnel.adapterName);
      expect(inbounds.where((i) => i['tag'] == 'mixed-in'), hasLength(1));
      expect(inbounds.where((i) => i['tag'] == 'tun'), hasLength(1));
      // Outbounds and routing are copied as they were.
      expect(jsonEncode(tunneled['outbounds']), jsonEncode(config['outbounds']));
      expect(jsonEncode(tunneled['routing']), jsonEncode(config['routing']));
      // The caller's config is untouched.
      expect((config['inbounds'] as List).first['settings'], {
        'name': 'xray0',
        'MTU': 1500,
      });
    });
  });

  group('Windows adapter check', () {
    test('passes with an up adapter and an IPv4 default route', () {
      final state = WindowsProbe.parseReport('''
ADAPTER=Up
ROUTE4=yes
ROUTE6=yes
BUILD=22631
''');
      expect(state.checked, isTrue);
      expect(state.passed, isTrue);
      expect(state.isWindows11, isTrue);
      expect(state.summary, contains('IPv4 + IPv6'));
    });

    test('fails when the default route still uses the physical NIC', () {
      final state = WindowsProbe.parseReport('''
ADAPTER=Up
ROUTE4=no
ROUTE6=no
BUILD=19045
''');
      expect(state.passed, isFalse);
      expect(state.routeV4, isFalse);
      expect(state.reason, contains('physical adapter'));
      expect(state.isWindows11, isFalse);
    });

    test('fails when the adapter was not created', () {
      final state = WindowsProbe.parseReport('''
ADAPTER=none
ROUTE4=no
ROUTE6=no
BUILD=22631
''');
      expect(state.passed, isFalse);
      expect(state.adapterPresent, isFalse);
      expect(state.reason, contains('did not create'));
    });

    test('IPv6 is reported but not required', () {
      final state = WindowsProbe.parseReport('''
ADAPTER=Up
ROUTE4=yes
ROUTE6=no
BUILD=22621
''');
      expect(state.passed, isTrue);
      expect(state.summary, 'Adapter up · IPv4 routed');
    });

    test('accepts the start when PowerShell did not answer', () {
      final state = WindowsProbe.parseReport('');
      expect(state.checked, isFalse);
      // A machine without PowerShell must not turn every tunnel into a proxy.
      expect(state.passed, isTrue);
      expect(state.summary, contains('skipped'));
    });
  });
}
