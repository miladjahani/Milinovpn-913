import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/services/mihomo_security_audit.dart';

void main() {
  group('Mihomo security audit IP classification', () {
    test('accepts public IPv4 and IPv6 addresses', () {
      expect(
        MihomoSecurityAudit.isGloballyRoutableAddress(
          InternetAddress('1.1.1.1'),
        ),
        isTrue,
      );
      expect(
        MihomoSecurityAudit.isGloballyRoutableAddress(
          InternetAddress('2606:4700:4700::1111'),
        ),
        isTrue,
      );
    });

    test('rejects private, loopback, link-local and documentation addresses', () {
      for (final value in [
        '10.0.0.1',
        '172.16.0.1',
        '192.168.1.1',
        '127.0.0.1',
        '169.254.1.1',
        '192.0.2.10',
        '203.0.113.5',
        '224.0.0.1',
        'fc00::1',
        'fe80::1',
        '::1',
        'ff02::1',
        '2001:db8::1',
      ]) {
        expect(
          MihomoSecurityAudit.isGloballyRoutableAddress(InternetAddress(value)),
          isFalse,
          reason: value,
        );
      }
    });
  });
}
