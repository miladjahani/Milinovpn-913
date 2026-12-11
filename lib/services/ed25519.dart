import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/digests/sha512.dart';

/// The Ed25519 public key for [seed] (RFC 8032), encoded as 32 bytes.
///
/// Proton registers a peer by its **ed25519** public key and derives the X25519
/// half itself, so one identity works with every server. PointyCastle (the only
/// crypto package this app depends on) exposes no Ed25519 key derivation, so the
/// curve arithmetic lives here: it is small, has no dependencies, and is checked
/// against the RFC 8032 test vectors in `test/ed25519_test.dart`.
Uint8List ed25519PublicKey(Uint8List seed) {
  if (seed.length != 32) {
    throw ArgumentError.value(seed.length, 'seed', 'Ed25519 seed must be 32 bytes');
  }
  final digest = SHA512Digest().process(seed);
  final scalar = _bytesToBigInt(digest.sublist(0, 32), clamped: true);
  final point = _scalarMult(_base, scalar);
  return _encode(point);
}

/// `clamp(SHA-512(seed)[0..32])` — the WireGuard private key that belongs to the
/// same ed25519 seed (`crypto_sign_ed25519_sk_to_curve25519`).
Uint8List ed25519ToX25519PrivateKey(Uint8List seed) {
  if (seed.length != 32) {
    throw ArgumentError.value(seed.length, 'seed', 'Ed25519 seed must be 32 bytes');
  }
  final digest = SHA512Digest().process(seed);
  final key = Uint8List.fromList(digest.sublist(0, 32));
  key[0] &= 248;
  key[31] &= 127;
  key[31] |= 64;
  return key;
}

/// The PEM Proton's `/vpn/v1/certificate` expects: SubjectPublicKeyInfo over the
/// **Ed25519** public key (OID 1.3.101.112, `302a300506032b6570032100` + 32
/// bytes). Proton derives the WireGuard peer from it server-side, so the OID
/// must be Ed25519; an X25519 OID here makes Proton answer
/// "Unable to read the key, please provide a valid EC key".
String ed25519PublicKeyPem(Uint8List seed) {
  const prefix = [0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00];
  final der = Uint8List.fromList([...prefix, ...ed25519PublicKey(seed)]);
  final body = base64Encode(der);
  return '-----BEGIN PUBLIC KEY-----\n$body\n-----END PUBLIC KEY-----\n';
}

// region curve arithmetic

final BigInt _p = (BigInt.one << 255) - BigInt.from(19);
final BigInt _d =
    (BigInt.from(-121665) * _inv(BigInt.from(121666))) % _p;
final BigInt _twoD = (BigInt.two * _d) % _p;
final BigInt _baseY = (BigInt.from(4) * _inv(BigInt.from(5))) % _p;
final BigInt _baseX = _recoverX(_baseY);

final _Point _base = _Point(_baseX, _baseY, BigInt.one, (_baseX * _baseY) % _p);
final _Point _identity = _Point(BigInt.zero, BigInt.one, BigInt.one, BigInt.zero);

BigInt _inv(BigInt value) => value.modPow(_p - BigInt.two, _p);

BigInt _recoverX(BigInt y) {
  final yy = (y * y) % _p;
  final numerator = (yy - BigInt.one) % _p;
  final denominator = _inv(((_d * yy) % _p) + BigInt.one);
  final xx = (numerator * denominator) % _p;
  var x = xx.modPow((_p + BigInt.from(3)) ~/ BigInt.from(8), _p);
  if ((x * x - xx) % _p != BigInt.zero) {
    final sqrtM1 = BigInt.two.modPow((_p - BigInt.one) ~/ BigInt.from(4), _p);
    x = (x * sqrtM1) % _p;
  }
  if (x.isOdd) x = _p - x;
  return x;
}

class _Point {
  final BigInt x;
  final BigInt y;
  final BigInt z;
  final BigInt t;
  const _Point(this.x, this.y, this.z, this.t);
}

/// Extended-coordinate addition (Hisil–Wong–Carter–Dawson), no inversions.
_Point _add(_Point p, _Point q) {
  final a = ((p.y - p.x) * (q.y - q.x)) % _p;
  final b = ((p.y + p.x) * (q.y + q.x)) % _p;
  final c = (p.t * _twoD * q.t) % _p;
  final d = (p.z * BigInt.two * q.z) % _p;
  final e = (b - a) % _p;
  final f = (d - c) % _p;
  final g = (d + c) % _p;
  final h = (b + a) % _p;
  return _Point((e * f) % _p, (g * h) % _p, (f * g) % _p, (e * h) % _p);
}

_Point _double(_Point p) {
  final a = (p.x * p.x) % _p;
  final b = (p.y * p.y) % _p;
  final c = (BigInt.two * p.z * p.z) % _p;
  final h = (a + b) % _p;
  final sum = (p.x + p.y) % _p;
  final e = (h - sum * sum) % _p;
  final g = (a - b) % _p;
  final f = (c + g) % _p;
  return _Point((e * f) % _p, (g * h) % _p, (f * g) % _p, (e * h) % _p);
}

_Point _scalarMult(_Point point, BigInt scalar) {
  var result = _identity;
  var addend = point;
  var k = scalar;
  while (k > BigInt.zero) {
    if (k.isOdd) result = _add(result, addend);
    addend = _double(addend);
    k >>= 1;
  }
  return result;
}

BigInt _bytesToBigInt(List<int> bytes, {bool clamped = false}) {
  final copy = Uint8List.fromList(bytes);
  if (clamped) {
    copy[0] &= 248;
    copy[31] &= 127;
    copy[31] |= 64;
  }
  var value = BigInt.zero;
  for (var i = copy.length - 1; i >= 0; i--) {
    value = (value << 8) | BigInt.from(copy[i]);
  }
  return value;
}

Uint8List _encode(_Point point) {
  final zInverse = _inv(point.z);
  final x = (point.x * zInverse) % _p;
  final y = (point.y * zInverse) % _p;
  final out = Uint8List(32);
  var value = y;
  final mask = BigInt.from(0xff);
  for (var i = 0; i < 32; i++) {
    out[i] = (value & mask).toInt();
    value >>= 8;
  }
  if (x.isOdd) out[31] |= 0x80;
  return out;
}

// endregion
