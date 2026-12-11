import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/models/mihomo_profile.dart';
import 'package:mili_vpn/models/mihomo_routes.dart';

const _sub = [MihomoSubscription(id: 'one', name: 'Primary', url: 'https://example.com/sub')];

/// The lines of one generated proxy group, from its `- name:` to the next one.
String _groupBlock(String yaml, String name) {
  final start = yaml.indexOf('- name: $name');
  if (start < 0) return '';
  final next = yaml.indexOf('- name: ', start + 1);
  return yaml.substring(start, next < 0 ? yaml.length : next);
}

void main() {
  test('defaults give every purpose a route and keep the global group', () {
    final routes = MihomoRoutes.defaults;
    expect(routes.groups.map((g) => g.id), ['ai', 'streaming', 'dev', 'social', 'global']);
    expect(routes.group('global').groupName, 'MILI');
    expect(routes.group('ai').groupName, 'MILI-AI');
    expect(routes.domainsOf(routes.group('ai')), contains('openai.com'));
    expect(routes.domainsOf(routes.group('global')), isEmpty);
  });

  test('a stored route keeps its lock and domains, new routes get defaults', () {
    final stored = MihomoRoutes.defaults
        .update('ai', (g) => g.copyWith(locked: true, domains: ['example.com'], mode: MihomoRouteMode.auto))
        .update('streaming', (g) => g.copyWith(enabled: false));
    final decoded = MihomoRoutes.decode(stored.encode());
    expect(decoded.group('ai').locked, isTrue);
    expect(decoded.group('ai').mode, MihomoRouteMode.auto);
    expect(decoded.group('ai').domains, ['example.com']);
    expect(decoded.group('streaming').enabled, isFalse);
    expect(decoded.group('social').enabled, isTrue, reason: 'missing routes come back');
    expect(MihomoRoutes.decode('not json').groups, hasLength(5));
  });

  test('the config writes a group and its rules per enabled route', () {
    final yaml = MihomoConfigBuilder.build(_sub);
    expect(_groupBlock(yaml, 'MILI-AI'), contains('type: select'));
    expect(yaml, contains('DOMAIN-SUFFIX,openai.com,MILI-AI'));
    expect(yaml, contains('DOMAIN-SUFFIX,netflix.com,MILI-STREAMING'));
    expect(yaml.trimRight().endsWith('MATCH,MILI'), isTrue, reason: 'the catch-all comes last');
  });

  test('a turned-off route leaves no group and no rule', () {
    final routes = MihomoRoutes.defaults.update('streaming', (g) => g.copyWith(enabled: false));
    final yaml = MihomoConfigBuilder.build(_sub, routes: routes);
    expect(yaml, isNot(contains('MILI-STREAMING')));
    expect(yaml, isNot(contains('netflix.com')));
    expect(yaml, contains('MATCH,MILI'));
  });

  test('purpose routes never fall back to direct, auto uses url-test', () {
    final routes = MihomoRoutes.defaults.update(
      'social',
      (g) => g.copyWith(mode: MihomoRouteMode.auto),
    );
    final yaml = MihomoConfigBuilder.build(_sub, routes: routes);
    for (final name in ['MILI-AI', 'MILI-DEV', 'MILI-STREAMING']) {
      final block = _groupBlock(yaml, name);
      expect(block, isNot(contains('DIRECT')), reason: name);
      expect(block, contains('use:'), reason: name);
    }
    final auto = _groupBlock(yaml, 'MILI-SOCIAL');
    expect(auto, contains('type: url-test'));
  });

  test('the global group never falls back to DIRECT', () {
    final global = _groupBlock(MihomoConfigBuilder.build(_sub), 'MILI');
    expect(global, contains('use:'));
    expect(global, isNot(contains('DIRECT')));
    final locked = MihomoConfigBuilder.build(
      _sub,
      routes: MihomoRoutes.defaults.update('global', (g) => g.copyWith(locked: true)),
    );
    expect(_groupBlock(locked, 'MILI'), isNot(contains('DIRECT')));
    expect(_groupBlock(locked, 'MILI'), contains('use:'));
  });

  test('the Windows controller is opened only for a desktop proxy run', () {
    expect(MihomoConfigBuilder.build(_sub), isNot(contains('external-controller')));
    expect(
      MihomoConfigBuilder.build(_sub, desktopTun: true),
      contains('external-controller: 127.0.0.1:9090'),
    );
    expect(
      MihomoConfigBuilder.build(_sub, desktopController: true),
      contains('external-controller: 127.0.0.1:9090'),
    );
  });
}
