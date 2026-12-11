import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/services/ed25519.dart';

Uint8List _hex(String value) => Uint8List.fromList([
  for (var i = 0; i < value.length; i += 2)
    int.parse(value.substring(i, i + 2), radix: 16),
]);

String _toHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  group('ed25519 public key', () {
    // RFC 8032, section 7.1, test vectors 1 and 2.
    const vectors = [
      (
        '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60',
        'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
      ),
      (
        '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb',
        '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c',
      ),
    ];

    for (final (seed, expected) in vectors) {
      test('derives $expected from its seed', () {
        final public = ed25519PublicKey(_hex(seed));
        expect(public.length, 32);
        expect(_toHex(public), expected);
      });
    }

    test('rejects a seed that is not 32 bytes', () {
      expect(
        () => ed25519PublicKey(Uint8List(31)),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('WireGuard key', () {
    test('is SHA-512(seed)[0..32] with the RFC 7748 clamp', () {
      final key = ed25519ToX25519PrivateKey(
        _hex('9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60'),
      );
      expect(key.length, 32);
      expect(key[0] & 0x07, 0, reason: 'low three bits are cleared');
      expect(key[31] & 0x80, 0, reason: 'top bit is cleared');
      expect(key[31] & 0x40, 0x40, reason: 'second-highest bit is set');
    });
  });

  test('PEM is SubjectPublicKeyInfo over the raw key', () {
    final seed = _hex(
      '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60',
    );
    final pem = ed25519PublicKeyPem(seed);
    expect(pem, startsWith('-----BEGIN PUBLIC KEY-----\n'));
    expect(pem, endsWith('\n-----END PUBLIC KEY-----\n'));
    final body = pem.split('\n')[1];
    final der = base64Decode(body);
    // Ed25519 OID (1.3.101.112); anything else is rejected by Proton.
    expect(
      der.sublist(0, 12),
      [0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00],
    );
    expect(_toHex(der.sublist(12)), _toHex(ed25519PublicKey(seed)));
  });
}
