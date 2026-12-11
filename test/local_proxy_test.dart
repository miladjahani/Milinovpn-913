import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/services/local_proxy.dart';

void main() {
  group('LocalProxy.proxyString', () {
    tearDown(() => LocalProxy.credentials = null);

    test('encodes reserved characters in credentials', () {
      LocalProxy.credentials = (user: 'user:@/ name', pass: 'p@ss:/?#%');
      expect(
        LocalProxy.proxyString,
        'PROXY user%3A%40%2F%20name:p%40ss%3A%2F%3F%23%25@127.0.0.1:10808',
      );
    });

    test('omits authentication when LAN auth is disabled', () {
      LocalProxy.credentials = null;
      expect(LocalProxy.proxyString, 'PROXY 127.0.0.1:10808');
    });
  });
}
