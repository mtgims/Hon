import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:pointycastle/export.dart' as pc;

import 'secrets.dart';

/// What the user takes from one device to the other to link them, by QR code ([link]) or by typing
/// [shown]: 11 random characters and one that catches a mistyped one. It's good for one meeting,
/// where the lasting key is handed over.
class LinkCode {
  const LinkCode._(this._chars);
  final String _chars;

  // Crockford's base 32: nothing that looks like something else.
  static const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ', _random = 11;

  factory LinkCode.random() {
    final chars = [for (var i = 0; i < _random; i++) _alphabet[_rnd.nextInt(32)]].join();
    return LinkCode._(chars + _check(chars));
  }

  /// [text] as a person types it, or null when it isn't a code.
  static LinkCode? parse(String text) {
    final chars = text.toUpperCase().replaceAll(RegExp(r'[\s-]'), '').replaceAll('O', '0').replaceAll(RegExp('[IL]'), '1');
    if (chars.length != _random + 1 || !chars.split('').every(_alphabet.contains)) return null;
    return _check(chars.substring(0, _random)) == chars[_random] ? LinkCode._(chars) : null;
  }

  /// The code of a [link], or null when it isn't one.
  static LinkCode? fromLink(String link) {
    final u = Uri.tryParse(link.trim());
    return u != null && u.isScheme('hon') && u.host == 'link' ? parse(u.queryParameters['code'] ?? '') : null;
  }

  // Luhn's, for 32 characters: any one mistyped is caught, and nearly any two swapped.
  static String _check(String chars) {
    var sum = 0, twice = true;
    for (final c in chars.split('').reversed) {
      final n = _alphabet.indexOf(c) * (twice ? 2 : 1);
      sum += n ~/ 32 + n % 32;
      twice = !twice;
    }
    return _alphabet[(32 - sum % 32) % 32];
  }

  String get shown => '${_chars.substring(0, 4)}-${_chars.substring(4, 8)}-${_chars.substring(8)}';
  Uri get link => linkAt(const []);

  /// With the [addresses] of the device that shows it, for one on the same network.
  Uri linkAt(List<String> addresses) => Uri(scheme: 'hon', host: 'link', queryParameters: {'code': shown, if (addresses.isNotEmpty) 'at': addresses.join(' ')});

  /// The addresses a [link] came with, as they're written in it.
  static List<String> addressesOf(String link) => [...?Uri.tryParse(link.trim())?.queryParameters['at']?.split(' ').take(4)];

  /// The key both devices work out from it. Slow on purpose: whoever sees the meeting on a relay
  /// would have to do this for every code there is.
  Future<SyncKey> key() {
    final chars = _chars;
    return Isolate.run(() => SyncKey(scrypt(utf8.encode(chars), utf8.encode('hon-link/1'), n: 1 << 15, r: 8, p: 1, length: 32)));
  }
}

/// A key devices share: a [LinkCode]'s for their meeting, and the lasting one linked devices have.
class SyncKey {
  SyncKey(this.bytes) {
    if (bytes.length != 32) throw ArgumentError('A key is 32 bytes');
  }
  factory SyncKey.random() => SyncKey(randomBytes(32));
  final Uint8List bytes;

  /// [data], readable only with this key and as [what] it is ("changes/…"), so nobody in between
  /// can pass off one thing as another. How long [data] is shows only roughly.
  ///
  /// `1`, 32 random bytes, then ChaCha20-Poly1305 over the length (4 bytes, big endian), [data] and
  /// zeros; its key and nonce come from this one, the random bytes and [what], by HKDF-SHA256.
  Uint8List seal(Uint8List data, String what) {
    final salt = randomBytes(_saltLength), padded = Uint8List(_padded(4 + data.length));
    ByteData.sublistView(padded).setUint32(0, data.length);
    padded.setAll(4, data);
    return Uint8List.fromList([_sealed, ...salt, ..._cipher(true, salt, what, padded)!]);
  }

  /// What [seal] was given, or null: another key's, changed on the way, or not [what] it should be.
  Uint8List? open(Uint8List sealed, String what) {
    const head = 1 + _saltLength;
    if (sealed.length < head + 4 + 16 || sealed[0] != _sealed) return null;
    final padded = _cipher(false, Uint8List.sublistView(sealed, 1, head), what, Uint8List.sublistView(sealed, head));
    if (padded == null) return null;
    final length = ByteData.sublistView(padded).getUint32(0);
    return 4 + length > padded.length ? null : Uint8List.sublistView(padded, 4, 4 + length);
  }

  static const _sealed = 1, _saltLength = 32;

  static int _padded(int n) {
    if (n > 4096) return (n + 4095) ~/ 4096 * 4096;
    var size = 256;
    while (size < n) {
      size *= 2;
    }
    return size;
  }

  Uint8List? _cipher(bool sealing, Uint8List salt, String what, Uint8List data) {
    final k = hkdf(bytes, salt, 'hon-sync/1 seal $what', 44);
    final c = pc.ChaCha20Poly1305(pc.ChaCha7539Engine(), pc.Poly1305())
      ..init(sealing, pc.AEADParameters(pc.KeyParameter(Uint8List.sublistView(k, 0, 32)), 128, Uint8List.sublistView(k, 32), Uint8List(0)));
    // Not its `process`: that one neither adds the tag nor checks it, and opens anything.
    final out = Uint8List(c.getOutputSize(data.length));
    final done = c.processBytes(data, 0, data.length, out, 0);
    try {
      c.doFinal(out, done);
    } on ArgumentError {
      return null;
    }
    return out;
  }

  /// The name these devices go by on relays: one of its own, which says nothing of this key.
  late final RelayKey relay = RelayKey._(_scalar(hkdf(bytes, Uint8List(0), 'hon-sync/1 relay', 48)));

  @override
  String toString() => 'SyncKey';
}

/// Signs what's left on a relay, as relays ask of everyone (BIP-340).
class RelayKey {
  RelayKey._(this._d);
  final BigInt _d;

  /// From the 32 bytes of [secret], as test vectors have it.
  factory RelayKey.of(Uint8List secret) => RelayKey._(_int(secret));

  late final pc.ECPoint _public = (_curve.G * _d)!;
  late final String public = _hex(_x(_public));

  /// Of the 32 bytes [id]; [random] is 32 new bytes each time but in tests.
  String sign(Uint8List id, {Uint8List? random}) {
    final d = _even(_public) ? _d : _curve.n - _d, px = _x(_public);
    final t = _fromInt(d ^ _int(_tagged('BIP0340/aux', random ?? randomBytes(32))));
    final k0 = _int(_tagged('BIP0340/nonce', [...t, ...px, ...id])) % _curve.n;
    final r = (_curve.G * k0)!, k = _even(r) ? k0 : _curve.n - k0, rx = _x(r);
    final e = _int(_tagged('BIP0340/challenge', [...rx, ...px, ...id])) % _curve.n;
    return _hex(rx) + _hex(_fromInt((k + e * d) % _curve.n));
  }

  static Uint8List _tagged(String tag, List<int> data) {
    final t = sha256.convert(utf8.encode(tag)).bytes;
    return Uint8List.fromList(sha256.convert([...t, ...t, ...data]).bytes);
  }

  @override
  String toString() => 'RelayKey $public';
}

/// A device's own pair of keys, for what one linked device tells another without the rest: the new
/// lasting key, when one of them is removed.
class DeviceKey {
  DeviceKey(this.secret) : _d = _int(secret) {
    if (secret.length != 32 || _d == BigInt.zero || _d >= _curve.n) throw ArgumentError('Not a key');
  }
  factory DeviceKey.random() => DeviceKey(_fromInt(_scalar(randomBytes(48))));
  final Uint8List secret;
  final BigInt _d;

  /// What the other devices know it by.
  late final String public = _hex((_curve.G * _d)!.getEncoded());

  /// The key only this device and the one whose [public] is [other] have, so what's sealed with it
  /// is also known to come from one of the two. A [FormatException] when [other] isn't a key.
  SyncKey shared(String other) {
    pc.ECPoint? q;
    try {
      q = _curve.curve.decodePoint(_unhex(other));
    } on ArgumentError {
      q = null;
    }
    if (q == null || q.isInfinity || !_onCurve(q)) throw const FormatException("Not a device's key");
    final pair = [public, other.toLowerCase()]..sort();
    return SyncKey(hkdf(_x((q * _d)!), Uint8List(0), 'hon-sync/1 pair ${pair.join(' ')}', 32));
  }

  static bool _onCurve(pc.ECPoint q) => q.y!.square() == q.x! * q.x!.square() + _curve.curve.b!;

  @override
  String toString() => 'DeviceKey $public';
}

/// This device's keys, kept in the system's keyring and nowhere else; without one they last until
/// Hon closes.
class SyncKeys {
  const SyncKeys(this.shared, this.device, [this.old = const []]);
  final SyncKey shared;
  final DeviceKey device;

  /// The keys before [shared], the last first: a linked device that was off still comes with one,
  /// and is told of the new one.
  final List<SyncKey> old;
  static const mostOld = 5;

  static const _name = 'sync.keys';

  /// Null when this device isn't linked.
  static SyncKeys? of(Secrets secrets) {
    if (secrets[_name].split('.') case [final a, final b, ...final old]) {
      try {
        return SyncKeys(SyncKey(_unhex(a)), DeviceKey(_unhex(b)), [for (final k in old) SyncKey(_unhex(k))]);
      } on ArgumentError {
        return null;
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  Future<void> save(Secrets secrets) => secrets.set(_name, [shared.bytes, device.secret, for (final k in old) k.bytes].map(_hex).join('.'));
  static Future<void> forget(Secrets secrets) => secrets.set(_name, '');

  @override
  String toString() => 'SyncKeys';
}

// ---------------------------------------------------------------- what they're made of

final _rnd = Random.secure();
Uint8List randomBytes(int n) => Uint8List.fromList([for (var i = 0; i < n; i++) _rnd.nextInt(256)]);

Uint8List scrypt(List<int> password, List<int> salt, {required int n, required int r, required int p, required int length}) =>
    (pc.Scrypt()..init(pc.ScryptParameters(n, r, p, length, Uint8List.fromList(salt)))).process(Uint8List.fromList(password));

Uint8List hkdf(Uint8List key, Uint8List salt, String info, int length) => hkdfBytes(key, salt, utf8.encode(info), length);

Uint8List hkdfBytes(Uint8List key, Uint8List salt, Uint8List info, int length) {
  final d = pc.HKDFKeyDerivator(pc.SHA256Digest())..init(pc.HkdfParameters(key, length, salt, info));
  final out = Uint8List(length);
  d.deriveKey(null, 0, out, 0);
  return out;
}

final _curve = pc.ECCurve_secp256k1();

// From 48 bytes, so no key is likelier than another.
BigInt _scalar(Uint8List bytes) => _int(bytes) % (_curve.n - BigInt.one) + BigInt.one;

bool _even(pc.ECPoint p) => p.y!.toBigInteger()!.isEven;
Uint8List _x(pc.ECPoint p) => _fromInt(p.x!.toBigInteger()!);
BigInt _int(List<int> b) => b.isEmpty ? BigInt.zero : BigInt.parse(_hex(b), radix: 16);
Uint8List _fromInt(BigInt v) => _unhex(v.toRadixString(16).padLeft(64, '0'));
String _hex(List<int> b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
Uint8List _unhex(String s) {
  if (s.length.isOdd || !RegExp(r'^[0-9a-fA-F]*$').hasMatch(s)) throw const FormatException('Not hex');
  return Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
}
