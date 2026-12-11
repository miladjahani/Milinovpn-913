import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/desktop/desktop_net.dart';

void main() {
  group('desktop measurements', () {
    test('a port answers only while something listens on it', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      expect(await DesktopNet.listening(server.port), isTrue);

      final closed = server.port;
      await server.close();
      expect(await DesktopNet.listening(closed), isFalse);
    });

    test('the interface counters are read without throwing', () async {
      await DesktopNet.resetTraffic();
      final first = await DesktopNet.traffic();
      expect(first.up, greaterThanOrEqualTo(0));
      expect(first.down, greaterThanOrEqualTo(0));
      expect(first.totalUp, greaterThanOrEqualTo(0));
      expect(first.totalDown, greaterThanOrEqualTo(0));
      // A second sample has a rate (or 0 while the machine is idle), never a negative one.
      await Future<void>.delayed(const Duration(milliseconds: 350));
      final second = await DesktopNet.traffic();
      expect(second.up, greaterThanOrEqualTo(0));
      expect(second.down, greaterThanOrEqualTo(0));
      expect(second.totalDown, greaterThanOrEqualTo(first.totalDown));
    });

    test('verification fails when nothing listens on the proxy port', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();
      final result = await DesktopNet.verify(port: port);
      expect(result.ok, isFalse);
      expect(result.reason, contains('nothing is listening'));
    });
  });
}
