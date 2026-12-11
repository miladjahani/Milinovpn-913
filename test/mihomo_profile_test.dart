import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/models/mihomo_profile.dart';
import 'package:mili_vpn/services/mihomo_controller.dart';

void main() {
  test('subscriptions round-trip through the independent prefs payload', () {
    const items = [
      MihomoSubscription(
        id: 'one',
        name: 'Primary',
        url: 'https://example.com/sub?token=a&format=clash',
      ),
    ];
    final decoded = MihomoSubscription.decodeList(
      MihomoSubscription.encodeList(items),
    );
    expect(decoded, hasLength(1));
    expect(decoded.single.name, 'Primary');
    expect(decoded.single.url, contains('token=a'));
  });

  test('config contains a provider and the selectable aggregation group', () {
    const items = [
      MihomoSubscription(
        id: 'one',
        name: 'Primary',
        url: 'https://example.com/sub',
      ),
    ];
    final yaml = MihomoConfigBuilder.build(items);
    expect(yaml, contains('proxy-providers:'));
    expect(yaml, contains('mili_0:'));
    expect(yaml, contains('use:'));
    expect(yaml, contains('- mili_0'));
    expect(yaml, contains('name: MILI'));
    expect(yaml, contains('MATCH,MILI'));
  });

test('desktop external controller is protected by its session secret', () {
  const items = [
    MihomoSubscription(
      id: 'one',
      name: 'Primary',
      url: 'https://example.com/sub',
    ),
  ];
  final yaml = MihomoConfigBuilder.build(
    items,
    desktopController: true,
    controllerSecret: 'random-session-secret',
  );
  expect(yaml, contains('external-controller: 127.0.0.1:9090'));
  expect(yaml, contains('secret: random-session-secret'));
});

test('global selector never defaults to DIRECT ahead of subscription nodes', () {
  const items = [
    MihomoSubscription(
      id: 'one',
      name: 'Primary',
      url: 'https://example.com/sub',
    ),
  ];
  final yaml = MihomoConfigBuilder.build(items);
  final globalStart = yaml.indexOf('  - name: MILI\n');
  final globalEnd = yaml.indexOf('  - name: MILI-', globalStart + 1);
  final globalGroup = yaml.substring(
    globalStart,
    globalEnd < 0 ? yaml.indexOf('rules:') : globalEnd,
  );
  expect(globalGroup, contains('    use:'));
  expect(globalGroup, isNot(contains('DIRECT')));
});

}


test('subscription URL validation accepts signed HTTP URLs and rejects unsafe schemes', () {
  expect(
    MihomoSubscription.validateUrl('https://example.com/sub?token=a%2Fb&format=clash'),
    isNull,
  );
  expect(MihomoSubscription.validateUrl('http://127.0.0.1:8080/sub'), isNull);
  expect(MihomoSubscription.validateUrl(''), isNotNull);
  expect(MihomoSubscription.validateUrl('example.com/sub'), isNotNull);
  expect(MihomoSubscription.validateUrl('file:///etc/passwd'), isNotNull);
  expect(MihomoSubscription.validateUrl('ftp://example.com/sub'), isNotNull);
  expect(MihomoSubscription.validateUrl('https://user:pass@example.com/sub'), isNotNull);
});

test('subscription diagnostics recognize Clash YAML', () {
  final result = MihomoSubscriptionDiagnosis.inspect(
    statusCode: 200,
    headers: {'content-type': 'application/yaml'},
    body: 'proxies:\n  - name: node-a\n    type: vmess\nproxy-groups:\n  - name: AUTO\n    type: select\n    proxies: [node-a]\nrules:\n  - MATCH,AUTO',
  );
  expect(result.usable, isTrue);
  expect(result.code, 'clash_yaml');
});

test('subscription diagnostics distinguish HTML challenge and HTTP errors', () {
  final html = MihomoSubscriptionDiagnosis.inspect(
    statusCode: 200, headers: {'content-type': 'text/html'},
    body: '<html><title>Just a moment...</title>cf-chl-abc</html>',
  );
  expect(html.usable, isFalse);
  expect(html.code, 'html_challenge');
  final denied = MihomoSubscriptionDiagnosis.inspect(
    statusCode: 403, headers: const {}, body: 'denied',
  );
  expect(denied.code, 'forbidden');
});

test('subscription diagnostics identify URI and Base64 URI subscriptions', () {
  final uri = MihomoSubscriptionDiagnosis.inspect(
    statusCode: 200, headers: const {}, body: 'vless://uuid@example.com:443#node',
  );
  expect(uri.code, 'uri_subscription');
  final encoded = base64.encode(utf8.encode('vless://uuid@example.com:443#node'));
  final b64 = MihomoSubscriptionDiagnosis.inspect(
    statusCode: 200, headers: const {}, body: encoded,
  );
  expect(b64.code, 'base64_uri_subscription');
});

test('subscription diagnostics reject empty and malformed payloads', () {
  expect(MihomoSubscriptionDiagnosis.inspect(statusCode: 200, headers: const {}, body: ' ').code, 'empty');
  expect(MihomoSubscriptionDiagnosis.inspect(statusCode: 200, headers: const {}, body: 'not a provider').code, 'unknown_format');
  expect(MihomoSubscriptionDiagnosis.inspect(statusCode: 200, headers: const {}, body: 'rules:\n  - MATCH,DIRECT').code, 'yaml_incomplete');
});


test('Mihomo route readiness never treats policy adapters as usable exits', () {
  expect(MihomoController.isUsableExitName('DIRECT'), isFalse);
  expect(MihomoController.isUsableExitName('REJECT'), isFalse);
  expect(MihomoController.isUsableExitName('PASS'), isFalse);
  expect(MihomoController.isUsableExitName('Frankfurt-01'), isTrue);
});
