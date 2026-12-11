import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mili_vpn/services/proton.dart';
import 'package:mili_vpn/services/proxy_uri.dart';

const _seed = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';

ProtonIdentity _identity() => const ProtonIdentity(_seed);

void main() {
  group('identity', () {
    test('is deterministic: the same seed yields the same keys', () {
      final a = _identity();
      final b = _identity();
      expect(a.privateKeyBase64, b.privateKeyBase64);
      expect(a.publicKeyPem, b.publicKeyPem);
      expect(base64Decode(a.privateKeyBase64).length, 32);
    });

    test('generates and restores a 32-byte seed', () {
      final generated = ProtonIdentity.generate();
      expect(base64Decode(generated.seedBase64).length, 32);
      expect(ProtonIdentity.fromStored(generated.seedBase64)?.seedBase64,
          generated.seedBase64);
      expect(ProtonIdentity.fromStored('not base64'), isNull);
      expect(ProtonIdentity.fromStored(null), isNull);
    });
  });

  group('profile link', () {
    const server = ProtonServer(
      name: 'NL-FREE#12',
      country: 'NL',
      city: 'Amsterdam',
      entryIp: '203.0.113.10',
      peerPublicKey: 'cGVlci1rZXk=',
    );

    test('round-trips through the chain-proxy parser', () {
      final profile = ProtonProfile(server: server, port: 51820);
      final parsed = ProxyUri.parse(profile.link(_identity()));
      expect(parsed.protocol, 'wireguard');
      expect(parsed.server, '203.0.113.10');
      expect(parsed.port, 51820);
      expect(parsed['publickey'], 'cGVlci1rZXk=');
      expect(parsed['privateKey'], _identity().privateKeyBase64);
      expect(parsed['address'], contains('10.2.0.2/32'));
      expect(parsed['dns'], contains('10.2.0.1'));
      expect(parsed['allowedips'], contains('0.0.0.0/0'));
      expect(parsed.remark, 'NL-FREE#12');
    });

    test('lists the interface addresses without an encoded space', () {
      final parsed = ProxyUri.parse(
        ProtonProfile(server: server, port: 51820).link(_identity()),
      );
      // A space after the comma becomes "+" in the link and Xray's netip.ParsePrefix
      // rejects it as "+2a07:…/128".
      expect(parsed['address'], '10.2.0.2/32,2a07:b944::2:2/128');
      expect(parsed['dns'], '10.2.0.1,2a07:b944::2:1');
      expect(parsed['allowedips'], '0.0.0.0/0,::/0');
    });

    test('reads a link whose address list keeps the encoded space', () {
      final parsed = ProxyUri.parse(
        'wireguard://${Uri.encodeComponent(_identity().privateKeyBase64)}'
        '@203.0.113.10:51820?publickey=cGVlci1rZXk%3D'
        '&address=10.2.0.2%2F32%2C+2a07%3Ab944%3A%3A2%3A2%2F128',
      );
      expect(parsed['address'], '10.2.0.2/32, 2a07:b944::2:2/128');
    });

    test('keeps an IPv6 endpoint bracketed', () {
      const v6 = ProtonServer(
        name: 'V6',
        country: 'NL',
        city: '',
        entryIp: '2a07:b944::1',
        peerPublicKey: 'a2V5',
      );
      final link = ProtonProfile(server: v6, port: 443).link(_identity());
      expect(link, contains('@[2a07:b944::1]:443'));
      final parsed = ProxyUri.parse(link);
      expect(parsed.server, '2a07:b944::1');
      expect(parsed.port, 443);
    });
  });

  test('parses the bundled node list and skips incomplete entries', () {
    final servers = parseProtonBundledNodes(
      jsonEncode({
        'nodes': [
          {
            'server_name': 'CH-FREE#10',
            'country': 'CH',
            'city': 'Zurich',
            'entry_ip': '135.136.39.2',
            'peer_public_key': 'a2V5',
          },
          {'server_name': 'BROKEN', 'entry_ip': '1.2.3.4'},
        ],
      }),
    );
    expect(servers, hasLength(1));
    expect(servers.single.name, 'CH-FREE#10');
    expect(servers.single.place, 'CH · Zurich');
  });

  test('ranks answered servers by latency, then load, then name', () {
    const fast = ProtonServer(
      name: 'A',
      country: 'NL',
      city: '',
      entryIp: '1.1.1.1',
      peerPublicKey: 'k',
      load: 90,
    );
    const slow = ProtonServer(
      name: 'B',
      country: 'DE',
      city: '',
      entryIp: '2.2.2.2',
      peerPublicKey: 'k',
      load: 1,
    );
    const dead = ProtonServer(
      name: 'C',
      country: 'FR',
      city: '',
      entryIp: '3.3.3.3',
      peerPublicKey: 'k',
      load: 1,
    );
    final ranked = rankProtonPings(const [
      ProtonPing(dead, null),
      ProtonPing(slow, 80),
      ProtonPing(fast, 20),
    ]);
    expect(ranked.map((p) => p.server.name), ['A', 'B', 'C']);
  });

  group('api', () {
    test('creates a credentialless session, lists free servers and registers a key',
        () async {
      final calls = <String>[];
      final client = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        switch (request.url.path) {
          case '/auth/v4/sessions':
            return http.Response(
              jsonEncode({
                'UID': 'uid-1',
                'AccessToken': 'token-1',
                'RefreshToken': 'refresh-1',
              }),
              200,
            );
          case '/auth/v4/credentialless':
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['Payload'], isA<Map>());
            return http.Response(
              jsonEncode({
                'UID': 'uid-1',
                'AccessToken': 'token-2',
                'RefreshToken': 'refresh-2',
                'Scopes': ['user', 'vpn'],
              }),
              200,
            );
          case '/vpn/logicals':
            expect(request.url.queryParameters['Tier'], '0');
            return http.Response(
              jsonEncode({
                'LogicalServers': [
                  {
                    'Name': 'NL-FREE#1',
                    'ExitCountry': 'NL',
                    'City': 'Amsterdam',
                    'Tier': 0,
                    'Status': 1,
                    'Load': 12,
                    'Score': 0.5,
                    'Servers': [
                      {
                        'Status': 1,
                        'EntryIP': '203.0.113.10',
                        'X25519PublicKey': 'peer-key',
                      },
                    ],
                  },
                  {
                    'Name': 'PAID',
                    'ExitCountry': 'US',
                    'Tier': 2,
                    'Status': 1,
                    'Servers': [
                      {
                        'Status': 1,
                        'EntryIP': '198.51.100.1',
                        'X25519PublicKey': 'paid-key',
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          case '/vpn/v1/certificate':
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['Mode'], 'persistent');
            expect(body['ClientPublicKeyMode'], 'EC');
            expect('${body['ClientPublicKey']}', contains('BEGIN PUBLIC KEY'));
            return http.Response(
              jsonEncode({'ExpirationTime': 2000000000}),
              200,
            );
        }
        return http.Response('', 404);
      });

      final api = ProtonApi(client: client);
      final session = await api.credentiallessSession(_identity());
      expect(session.accessToken, 'token-2');
      final servers = await api.freeServers(session);
      expect(servers, hasLength(1));
      expect(servers.single.name, 'NL-FREE#1');
      expect(servers.single.entryIp, '203.0.113.10');
      final expiry = await api.registerClientKey(session, _identity());
      expect(expiry.year, 2033);
      expect(calls, contains('POST /vpn/v1/certificate'));
    });

    test('rejects a session without the vpn scope', () async {
      final client = MockClient((request) async {
        if (request.url.path == '/auth/v4/sessions') {
          return http.Response(
            jsonEncode({'UID': 'u', 'AccessToken': 'a', 'RefreshToken': 'r'}),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'UID': 'u',
            'AccessToken': 'a',
            'Scopes': ['user'],
          }),
          200,
        );
      });
      final api = ProtonApi(client: client);
      expect(
        () => api.credentiallessSession(_identity()),
        throwsA(
          isA<ProtonException>().having(
            (e) => e.message,
            'message',
            contains('VPN scope'),
          ),
        ),
      );
    });

    test('surfaces an API error without retrying the second host', () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response(
          jsonEncode({'Error': 'Invalid payload', 'Code': 400}),
          400,
        );
      });
      final api = ProtonApi(client: client);
      await expectLater(
        api.credentiallessSession(_identity()),
        throwsA(
          isA<ProtonException>().having(
            (e) => e.message,
            'message',
            contains('Invalid payload'),
          ),
        ),
      );
      expect(requests, 1);
    });

    test('retries once when the session is already tied', () async {
      var credentiallessCalls = 0;
      final client = MockClient((request) async {
        if (request.url.path == '/auth/v4/sessions') {
          return http.Response(
            jsonEncode({'UID': 'u', 'AccessToken': 'a', 'RefreshToken': 'r'}),
            200,
          );
        }
        credentiallessCalls++;
        if (credentiallessCalls == 1) {
          return http.Response(
            jsonEncode({'Error': 'Session already tied to a user'}),
            400,
          );
        }
        return http.Response(
          jsonEncode({
            'UID': 'u',
            'AccessToken': 'fresh',
            'RefreshToken': 'r',
            'Scopes': ['vpn'],
          }),
          200,
        );
      });
      final session = await ProtonApi(
        client: client,
      ).credentiallessSession(_identity());
      expect(session.accessToken, 'fresh');
      expect(credentiallessCalls, 2);
    });

    test('falls back to the second host after a transport failure', () async {
      var requests = 0;
      var failedOnce = false;
      final client = MockClient((request) async {
        requests++;
        if (!failedOnce) {
          failedOnce = true;
          throw http.ClientException('offline');
        }
        if (request.url.path == '/auth/v4/credentialless') {
          return http.Response(
            jsonEncode({
              'UID': 'u',
              'AccessToken': 'a',
              'RefreshToken': 'r',
              'Scopes': ['vpn'],
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({'UID': 'u', 'AccessToken': 'a', 'RefreshToken': 'r'}),
          200,
        );
      });
      final api = ProtonApi(client: client);
      final session = await api.credentiallessSession(_identity());
      expect(session.uid, 'u');
      expect(requests, greaterThan(1));
    });
  });

  test('generates ranked profiles end to end', () async {
    final client = MockClient((request) async {
      switch (request.url.path) {
        case '/auth/v4/sessions':
          return http.Response(
            jsonEncode({'UID': 'u', 'AccessToken': 'a', 'RefreshToken': 'r'}),
            200,
          );
        case '/auth/v4/credentialless':
          return http.Response(
            jsonEncode({
              'UID': 'u',
              'AccessToken': 'a',
              'RefreshToken': 'r',
              'Scopes': ['vpn'],
            }),
            200,
          );
        case '/vpn/logicals':
          return http.Response(
            jsonEncode({
              'LogicalServers': [
                for (var i = 0; i < 3; i++)
                  {
                    'Name': 'FREE#$i',
                    'ExitCountry': 'NL',
                    'City': 'Amsterdam',
                    'Tier': 0,
                    'Status': 1,
                    'Servers': [
                      {
                        'Status': 1,
                        'EntryIP': '203.0.113.$i',
                        'X25519PublicKey': 'key-$i',
                      },
                    ],
                  },
              ],
            }),
            200,
          );
        case '/vpn/v1/certificate':
          return http.Response(
            jsonEncode({'ExpirationTime': 2000000000}),
            200,
          );
      }
      return http.Response('', 404);
    });

    final stages = <ProtonStage>[];
    final generation = await generateProtonProfiles(
      identity: _identity(),
      client: client,
      onStage: stages.add,
      probe: (host) async => host.endsWith('.1') ? 15 : 40,
    );
    expect(generation.profiles, hasLength(3));
    expect(generation.profiles.first.server.entryIp, '203.0.113.1');
    expect(generation.profiles.first.latencyMs, 15);
    expect(generation.profiles.first.port, protonDefaultPort);
    expect(stages, [
      ProtonStage.session,
      ProtonStage.servers,
      ProtonStage.register,
      ProtonStage.measuring,
      ProtonStage.done,
    ]);
  });
}
