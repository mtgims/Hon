import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Ed25519 verification (RFC 8032, 5.1.7) for repo and app update signatures. Only public data goes
/// through here, so plain BigInt (not constant time) is fine.
bool ed25519Verify(List<int> publicKey, List<int> message, List<int> signature) {
  if (publicKey.length != 32 || signature.length != 64) return false;
  final a = _decompress(publicKey);
  final rBytes = signature.sublist(0, 32);
  final r = _decompress(rBytes);
  if (a == null || r == null) return false;
  final s = _le(signature.sublist(32));
  if (s >= _l) return false; // non-canonical: refused, as the RFC requires
  final h = _le(sha512.convert([...rBytes, ...publicKey, ...message]).bytes) % _l;
  return _equal(_mul(s, _g), _add(r, _mul(h, a)));
}

final _p = (BigInt.one << 255) - BigInt.from(19);
final _l = (BigInt.one << 252) + BigInt.parse('27742317777372353535851937790883648493');
final _d = (BigInt.from(-121665) * BigInt.from(121666).modInverse(_p)) % _p;
final _sqrtM1 = BigInt.two.modPow((_p - BigInt.one) >> 2, _p);
final _g = () {
  final y = (BigInt.from(4) * BigInt.from(5).modInverse(_p)) % _p;
  final x = _recoverX(y, 0)!;
  return [x, y, BigInt.one, (x * y) % _p];
}();

BigInt _le(List<int> b) {
  var n = BigInt.zero;
  for (var i = b.length - 1; i >= 0; i--) {
    n = (n << 8) | BigInt.from(b[i]);
  }
  return n;
}

BigInt? _recoverX(BigInt y, int sign) {
  if (y >= _p) return null;
  final x2 = ((y * y - BigInt.one) * (_d * y * y + BigInt.one).modInverse(_p)) % _p;
  if (x2 == BigInt.zero) return sign == 0 ? BigInt.zero : null;
  var x = x2.modPow((_p + BigInt.from(3)) >> 3, _p);
  if ((x * x - x2) % _p != BigInt.zero) x = (x * _sqrtM1) % _p;
  if ((x * x - x2) % _p != BigInt.zero) return null;
  if (x.isOdd != (sign == 1)) x = _p - x;
  return x;
}

/// Extended coordinates (X, Y, Z, T).
List<BigInt>? _decompress(List<int> bytes) {
  var y = _le(bytes);
  final sign = (y >> 255).toInt();
  y &= (BigInt.one << 255) - BigInt.one;
  final x = _recoverX(y, sign);
  if (x == null) return null;
  return [x, y, BigInt.one, (x * y) % _p];
}

List<BigInt> _add(List<BigInt> p, List<BigInt> q) {
  final a = ((p[1] - p[0]) * (q[1] - q[0])) % _p;
  final b = ((p[1] + p[0]) * (q[1] + q[0])) % _p;
  final c = (BigInt.two * p[3] * q[3] * _d) % _p;
  final d = (BigInt.two * p[2] * q[2]) % _p;
  final e = b - a, f = d - c, g = d + c, h = b + a;
  return [(e * f) % _p, (g * h) % _p, (f * g) % _p, (e * h) % _p];
}

List<BigInt> _mul(BigInt s, List<BigInt> p) {
  var q = [BigInt.zero, BigInt.one, BigInt.one, BigInt.zero];
  var x = p;
  while (s > BigInt.zero) {
    if (s.isOdd) q = _add(q, x);
    x = _add(x, x);
    s >>= 1;
  }
  return q;
}

bool _equal(List<BigInt> p, List<BigInt> q) =>
    (p[0] * q[2] - q[0] * p[2]) % _p == BigInt.zero && (p[1] * q[2] - q[1] * p[2]) % _p == BigInt.zero;

/// The public key of a 32-byte private key ([seed]).
Uint8List ed25519PublicKey(List<int> seed) => _encode(_mul(_secret(seed).$1, _g));

/// Signs [message] (RFC 8032, 5.1.6). Plain BigInt, so not constant time: meant for an
/// author signing their repo on their own machine, never for a server.
Uint8List ed25519Sign(List<int> seed, List<int> message) {
  final (a, prefix) = _secret(seed);
  final pub = _encode(_mul(a, _g));
  final r = _le(sha512.convert([...prefix, ...message]).bytes) % _l;
  final rBytes = _encode(_mul(r, _g));
  final k = _le(sha512.convert([...rBytes, ...pub, ...message]).bytes) % _l;
  final s = (r + k * a) % _l;
  return Uint8List.fromList([...rBytes, ..._leBytes(s)]);
}

(BigInt, List<int>) _secret(List<int> seed) {
  if (seed.length != 32) throw ArgumentError('An Ed25519 private key is 32 bytes');
  final h = sha512.convert(seed).bytes;
  final a = List<int>.of(h.sublist(0, 32));
  a[0] &= 248;
  a[31] = (a[31] & 127) | 64;
  return (_le(a), h.sublist(32));
}

List<int> _leBytes(BigInt n) => [for (var i = 0; i < 32; i++) ((n >> (8 * i)) & BigInt.from(255)).toInt()];

Uint8List _encode(List<BigInt> p) {
  final zi = p[2].modInverse(_p);
  final x = (p[0] * zi) % _p, y = (p[1] * zi) % _p;
  final b = _leBytes(y);
  if (x.isOdd) b[31] |= 128;
  return Uint8List.fromList(b);
}
