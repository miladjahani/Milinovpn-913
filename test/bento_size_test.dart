import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/models/bento_size.dart';
import 'package:mili_vpn/services/mili_live_scanner.dart';

void main() {
  group('BentoSize', () {
    test('whole-number presets keep their old ids', () {
      expect(const BentoSize(1, 1).id, '1x1');
      expect(const BentoSize(2, 3).id, '2x3');
      expect(BentoSize.parse('2x2'), const BentoSize(2, 2));
      expect(BentoSize.parse(null), const BentoSize(1, 1));
    });

    test('decimal sizes parse, round-trip and stay inside the limits', () {
      final half = BentoSize.tryParse('1.5x1.5');
      expect(half, const BentoSize(1.5, 1.5));
      expect(half!.id, '1.5x1.5');
      expect(BentoSize.parse(half.id), half);
      expect(BentoSize.tryParse('0.2x1'), isNull);
      expect(BentoSize.tryParse('3x1'), isNull);
      expect(BentoSize.tryParse('1x4'), isNull);
      expect(BentoSize.tryParse('wide'), isNull);
    });

    test('width and height grow with the footprint', () {
      const full = 360.0;
      const gap = 12.0;
      final small = const BentoSize(1, 1).width(full, gap);
      final mid = const BentoSize(1.5, 1.5);
      final wide = const BentoSize(2, 1).width(full, gap);
      expect(small, closeTo((full - gap) / 2, 0.01));
      expect(wide, closeTo(full, 0.01));
      expect(mid.width(full, gap), greaterThan(small));
      expect(mid.width(full, gap), lessThan(wide));
      expect(const BentoSize(1, 1).minHeight, 158);
      const beyond = BentoSize(1, 3);
      expect(beyond.minHeight, greaterThan(mid.minHeight));
      expect(
        const BentoSize(1, 2.5).minHeight,
        inExclusiveRange(
          const BentoSize(1, 2).minHeight,
          const BentoSize(1, 3).minHeight,
        ),
      );
    });

    test('a larger card shows more and larger tools', () {
      expect(const BentoSize(1, 1).toolSlots, 4);
      expect(const BentoSize(2, 3).toolSlots, 8);
      expect(
        const BentoSize(2, 3).toolIconSize,
        greaterThan(const BentoSize(1, 1).toolIconSize),
      );
      expect(
        const BentoSize(2, 3).toolLabelSize,
        greaterThan(const BentoSize(1, 1).toolLabelSize),
      );
      expect(const BentoSize(1, 1).compact, isTrue);
      expect(const BentoSize(1.5, 1).compact, isFalse);
    });
  });

  group('rankScanResults', () {
    MiliScanResult row(String ip, int ping, [double? mbps]) => MiliScanResult(
      ip: ip,
      country: 'IR',
      port: 443,
      pingMs: ping,
      mbps: mbps,
    );

    test('a measured download rate comes before a faster ping', () {
      final ranked = rankScanResults([
        row('3.3.3.3', 40),
        row('2.2.2.2', 90, 12.4),
        row('1.1.1.1', 20),
      ]);
      expect(ranked.first.ip, '2.2.2.2');
      expect(ranked.map((e) => e.ip).toList(), [
        '2.2.2.2',
        '1.1.1.1',
        '3.3.3.3',
      ]);
    });

    test('higher rates win, and unmeasured rows stay by ping', () {
      final ranked = rankScanResults([
        row('a', 10),
        row('b', 10, 5),
        row('c', 30, 20),
      ]);
      expect(ranked.map((e) => e.ip).toList(), ['c', 'b', 'a']);
    });
  });
}
