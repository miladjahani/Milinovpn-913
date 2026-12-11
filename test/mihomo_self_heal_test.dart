import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/services/mihomo_controller.dart';
import 'package:mili_vpn/services/mihomo_self_heal.dart';

void main() {
  group('MihomoSelfHealPolicy', () {
    test('ranks healthy alternate exits by measured delay', () {
      const group = MihomoGroupInfo(
        name: 'MILI',
        now: 'Current',
        nodes: [
          MihomoNodeInfo('Current', 20),
          MihomoNodeInfo('Slow', 180),
          MihomoNodeInfo('Fast', 45),
          MihomoNodeInfo('Offline', null),
          MihomoNodeInfo('DIRECT', 1),
          MihomoNodeInfo('REJECT', 2),
        ],
      );
      final result = MihomoSelfHealPolicy.alternatives(
        group,
        current: 'Current',
      );
      expect(result.map((node) => node.name), ['Fast', 'Slow']);
    });

    test('uses bounded exponential cooldown', () {
      expect(MihomoSelfHealPolicy.cooldown(0), const Duration(seconds: 30));
      expect(MihomoSelfHealPolicy.cooldown(1), const Duration(seconds: 60));
      expect(MihomoSelfHealPolicy.cooldown(2), const Duration(seconds: 120));
      expect(MihomoSelfHealPolicy.cooldown(99), const Duration(seconds: 480));
    });

    test('declares three consecutive failures before recovery', () {
      expect(MihomoSelfHealPolicy.failureThreshold, 3);
      expect(MihomoSelfHealPolicy.maxSwitchAttempts, 2);
    });
  });
}
