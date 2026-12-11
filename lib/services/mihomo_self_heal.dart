import '../models/mihomo_profile.dart';

/// Bounded recovery policy for a Mihomo selector. It deliberately avoids
/// policy adapters and the currently selected exit, and never loops forever.
class MihomoSelfHealPolicy {
  const MihomoSelfHealPolicy._();

  static const int failureThreshold = 3;
  static const int maxSwitchAttempts = 2;

  static List<MihomoNodeInfo> alternatives(
    MihomoGroupInfo group, {
    required String? current,
  }) {
    final candidates = group.nodes
        .where((node) =>
            node.alive &&
            node.name != current &&
            _isUsable(node.name))
        .toList();
    candidates.sort((a, b) => a.delay!.compareTo(b.delay!));
    return candidates;
  }

  static bool _isUsable(String name) {
    final value = name.trim().toUpperCase();
    return value.isNotEmpty &&
        !const {'DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', 'COMPATIBLE'}
            .contains(value);
  }

  static Duration cooldown(int consecutiveRecoveries) {
    final exponent = consecutiveRecoveries.clamp(0, 4).toInt();
    return Duration(seconds: 30 * (1 << exponent));
  }
}
