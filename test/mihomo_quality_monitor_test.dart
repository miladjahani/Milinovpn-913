import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/services/mihomo_quality_monitor.dart';

void main() {
  group('MihomoQualitySample', () {
    test('marks a sample degraded when every probe fails', () {
      final sample = MihomoQualitySample(
        measuredAt: DateTime.utc(2026),
        successfulProbes: 0,
        totalProbes: 3,
        averageLatencyMs: null,
        minLatencyMs: null,
        maxLatencyMs: null,
        packetLossPercent: 100,
        exitIp: null,
        exitIpChanged: false,
        errorCode: 'timeout',
      );
      expect(sample.degraded, isTrue);
    });

    test('does not mark a clean sample degraded', () {
      final sample = MihomoQualitySample(
        measuredAt: DateTime.utc(2026),
        successfulProbes: 3,
        totalProbes: 3,
        averageLatencyMs: 42,
        minLatencyMs: 38,
        maxLatencyMs: 47,
        packetLossPercent: 0,
        exitIp: '203.0.113.10',
        exitIpChanged: false,
        errorCode: null,
      );
      expect(sample.degraded, isFalse);
      expect(sample.averageLatencyMs, 42);
    });
  });
}

