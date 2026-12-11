import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mili_vpn/services/my_ip.dart';

void main() {
  test('parses /cdn-cgi/trace lines', () {
    final trace = parseTrace('fl=1\nip=203.0.113.7\nloc=DE\ncolo=FRA\n');
    expect(trace['ip'], '203.0.113.7');
    expect(trace['loc'], 'DE');
    expect(trace['colo'], 'FRA');
    expect(trace['missing'], isNull);
  });

  group('geo parsers', () {
    test('ipinfo.io', () {
      final info = parseIpInfo({
        'ip': '203.0.113.7',
        'city': 'Berlin',
        'region': 'Berlin',
        'country': 'DE',
        'loc': '52.52,13.40',
        'org': 'AS64500 Example ISP',
      })!;
      expect(info.country, 'DE');
      expect(info.city, 'Berlin');
      expect(info.asn, 'AS64500');
      expect(info.latitude, 52.52);
      expect(info.place, 'Berlin · DE');
      expect(info.network, 'AS64500 Example ISP');
    });

    test('ipapi.co', () {
      final info = parseIpApiCo({
        'ip': '203.0.113.7',
        'country_code': 'nl',
        'country_name': 'Netherlands',
        'city': 'Amsterdam',
        'region': 'North Holland',
        'org': 'Example',
        'asn': 'AS64500',
        'latitude': 52.3,
        'longitude': 4.9,
      })!;
      expect(info.country, 'NL');
      expect(info.countryName, 'Netherlands');
      expect(info.place, 'Amsterdam · Netherlands');
      expect(info.asn, 'AS64500');
    });

    test('ipwho.is', () {
      final info = parseIpWhoIs({
        'success': true,
        'ip': '203.0.113.7',
        'country': 'Germany',
        'country_code': 'DE',
        'city': 'Berlin',
        'region': 'Berlin',
        'connection': {'isp': 'Example', 'asn': 64500},
      })!;
      expect(info.country, 'DE');
      expect(info.isp, 'Example');
      expect(info.asn, 'AS64500');
    });

    test('ip-api.com', () {
      final info = parseIpApiCom({
        'status': 'success',
        'query': '203.0.113.7',
        'countryCode': 'DE',
        'country': 'Germany',
        'city': 'Berlin',
        'regionName': 'Berlin',
        'isp': 'Example',
        'as': 'AS64500 Example',
        'lat': 52.5,
        'lon': 13.4,
      })!;
      expect(info.country, 'DE');
      expect(info.asn, 'AS64500');
      expect(info.latitude, 52.5);
    });

    test('rejects a payload without a valid IP', () {
      expect(parseIpInfo({'ip': 'not-an-ip'}), isNull);
      expect(parseIpApiCom({'status': 'fail'}), isNull);
      expect(parseIpWhoIs({'success': false}), isNull);
    });
  });

  test('fetchMyIps falls back to the next echo and keeps the real location',
      () async {
    final client = MockClient((request) async {
      final url = request.url.toString();
      if (url == 'https://ipv4.icanhazip.com') {
        return http.Response('blocked', 503);
      }
      if (url == 'https://api.ipify.org') {
        return http.Response('203.0.113.7\n', 200);
      }
      if (url == 'https://ipinfo.io/203.0.113.7/json') {
        return http.Response(
          jsonEncode({
            'ip': '203.0.113.7',
            'city': 'Berlin',
            'region': 'Berlin',
            'country': 'DE',
            'org': 'AS64500 Example',
          }),
          200,
        );
      }
      return http.Response('', 404);
    });

    final ips = await fetchMyIps(proxyPort: 1, client: client);
    expect(ips.cloudflare, isNull);
    expect(ips.primary?.ip, '203.0.113.7');
    expect(ips.primary?.country, 'DE');
    expect(ips.primary?.city, 'Berlin');
    expect(ips.primary?.asn, 'AS64500');
  });

  test('fetchExitIp returns the first echo that answers', () async {
    final client = MockClient((request) async {
      if (request.url.toString() == 'https://ipv4.icanhazip.com') {
        return http.Response('203.0.113.9\n', 200);
      }
      return http.Response('', 500);
    });
    expect(await fetchExitIp(client: client), '203.0.113.9');
  });

  test('fetchDirectIpInfo uses Cloudflare trace when the echoes are blocked',
      () async {
    final client = MockClient((request) async {
      final url = request.url.toString();
      if (url == 'https://www.cloudflare.com/cdn-cgi/trace') {
        return http.Response('ip=198.51.100.9\nloc=FR\n', 200);
      }
      return http.Response('', 403);
    });

    final info = await fetchDirectIpInfo(client: client);
    expect(info?.ip, '198.51.100.9');
    expect(info?.country, isNull, reason: 'geo providers returned nothing');
  });

  test('countryFlag turns a code into regional indicators', () {
    expect(countryFlag('DE'), '🇩🇪');
    expect(countryFlag('us'), '🇺🇸');
  });
}
