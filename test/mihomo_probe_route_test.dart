import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/services/mihomo_probe_route.dart';
import 'package:mili_vpn/models/mihomo_profile.dart';

void main() {
  test('health probes are pinned to the local Mihomo mixed port', () {
    expect(MihomoProbeRoute.host, '127.0.0.1');
    expect(MihomoProbeRoute.mixedPort, 7892);
    expect(MihomoProbeRoute.directive, 'PROXY 127.0.0.1:7892');
    expect(MihomoProbeRoute.directive, isNot('DIRECT'));
    final config = MihomoConfigBuilder.build(const []);
    expect(config, contains('mixed-port: ${MihomoProbeRoute.mixedPort}'));
  });
}
