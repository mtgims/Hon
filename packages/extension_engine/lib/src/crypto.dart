import 'dart:convert';
import 'dart:io' show ZLibDecoder, gzip;
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:pointycastle/export.dart' as pc;
import 'package:qjs/qjs.dart';

/// `host.crypto`: hashes, HMAC, AES and encodings, done in Dart next to the engine. Bytes come
/// in as a string (UTF-8), `{hex}`, `{base64}` (also URL-safe), `{latin1}` or an array of
/// numbers, and go out in the encoding the script names.
Object? cryptoOp(String op, List<Object?> args) {
  final o = (args.elementAtOrNull(0) as Map?)?.cast<String, Object?>() ?? const {};
  switch (op) {
    case 'cryptoDigest':
      return _out(_digest(_name(o['algorithm']), _bytes(o['data'], 'data')), o['output'] ?? 'hex');
    case 'cryptoHmac':
      final key = _bytes(o['key'], 'key'), data = _bytes(o['data'], 'data');
      return _out(Uint8List.fromList(hashes.Hmac(_hash(_name(o['algorithm'])), key).convert(data).bytes), o['output'] ?? 'hex');
    case 'cryptoPbkdf2':
      final iterations = (o['iterations'] as num?)?.toInt() ?? 0, length = (o['length'] as num?)?.toInt() ?? 32;
      if (iterations < 1 || iterations > 1000000) throw JsHostError('badCrypto', 'iterations must be 1 to 1000000');
      if (length < 1 || length > 1024) throw JsHostError('badCrypto', 'length must be 1 to 1024 bytes');
      final d = pc.PBKDF2KeyDerivator(pc.HMac(_pcDigest(_name(o['algorithm'] ?? 'sha256')), _blockSize(_name(o['algorithm'] ?? 'sha256'))))
        ..init(pc.Pbkdf2Parameters(_bytes(o['salt'], 'salt'), iterations, length));
      return _out(d.process(_bytes(o['password'], 'password')), o['output'] ?? 'hex');
    case 'cryptoEncrypt':
      return _out(_aes(o, encrypt: true), o['output'] ?? 'base64');
    case 'cryptoDecrypt':
      return _out(_aes(o, encrypt: false), o['output'] ?? 'utf8');
    case 'cryptoEncode':
      return _out(_bytes(o['data'], 'data'), o['output'] ?? 'hex');
    case 'cryptoInflate':
      final format = '${o['format'] ?? 'zlib'}';
      final data = _bytes(o['data'], 'data');
      try {
        final out = switch (format) {
          'raw' => ZLibDecoder(raw: true).convert(data),
          'zlib' => ZLibDecoder().convert(data),
          'gzip' => gzip.decode(data),
          _ => throw JsHostError('badCrypto', 'Unknown format "$format": use raw, zlib or gzip'),
        };
        return _out(Uint8List.fromList(out), o['output'] ?? 'utf8');
      } on FormatException catch (e) {
        throw JsHostError('badCrypto', 'Could not inflate: ${e.message}');
      }
    case 'cryptoRandom':
      final n = (o['length'] as num?)?.toInt() ?? 16;
      if (n < 1 || n > 1024) throw JsHostError('badCrypto', 'length must be 1 to 1024 bytes');
      return _out(_randomBytes(n), o['output'] ?? 'hex');
  }
  throw JsHostError('unknownOp', 'Unknown host call $op');
}

const cryptoOps = {'cryptoDigest', 'cryptoHmac', 'cryptoPbkdf2', 'cryptoEncrypt', 'cryptoDecrypt', 'cryptoEncode', 'cryptoRandom', 'cryptoInflate'};

String _name(Object? a) => '${a ?? ''}'.toLowerCase().replaceAll('-', '');

hashes.Hash _hash(String a) => switch (a) {
      'md5' => hashes.md5,
      'sha1' => hashes.sha1,
      'sha224' => hashes.sha224,
      'sha256' => hashes.sha256,
      'sha384' => hashes.sha384,
      'sha512' => hashes.sha512,
      _ => throw JsHostError('badCrypto', 'Unknown hash "$a": use md5, sha1, sha224, sha256, sha384 or sha512'),
    };

pc.Digest _pcDigest(String a) => switch (a) {
      'md5' => pc.MD5Digest(),
      'sha1' => pc.SHA1Digest(),
      'sha224' => pc.SHA224Digest(),
      'sha256' => pc.SHA256Digest(),
      'sha384' => pc.SHA384Digest(),
      'sha512' => pc.SHA512Digest(),
      _ => throw JsHostError('badCrypto', 'Unknown hash "$a": use md5, sha1, sha224, sha256, sha384 or sha512'),
    };

int _blockSize(String a) => a == 'sha384' || a == 'sha512' ? 128 : 64;

Uint8List _digest(String a, Uint8List data) => Uint8List.fromList(_hash(a).convert(data).bytes);

final _rng = Random.secure();

Uint8List _randomBytes(int n) => Uint8List.fromList([for (var i = 0; i < n; i++) _rng.nextInt(256)]);

/// Bytes from a script value.
Uint8List _bytes(Object? v, String what) {
  try {
    return switch (v) {
      String s => Uint8List.fromList(utf8.encode(s)),
      List l => Uint8List.fromList([for (final b in l) (b as num).toInt() & 0xff]),
      Map m when m.length == 1 => switch ('${m.keys.single}') {
          'utf8' => Uint8List.fromList(utf8.encode('${m.values.single}')),
          'hex' => _hex('${m.values.single}'),
          'base64' => _base64('${m.values.single}'),
          'latin1' => Uint8List.fromList(latin1.encode('${m.values.single}')),
          final k => throw JsHostError('badCrypto', '$what: unknown encoding "$k"'),
        },
      null => throw JsHostError('badCrypto', '$what is missing'),
      _ => throw JsHostError('badCrypto', '$what must be a string, {hex}, {base64}, {latin1} or an array of bytes'),
    };
  } on FormatException catch (e) {
    throw JsHostError('badCrypto', '$what: ${e.message}');
  }
}

Uint8List _hex(String s) {
  final t = s.replaceAll(RegExp(r'\s'), '');
  if (t.length.isOdd || !RegExp(r'^[0-9a-fA-F]*$').hasMatch(t)) throw const FormatException('not hex');
  return Uint8List.fromList([for (var i = 0; i < t.length; i += 2) int.parse(t.substring(i, i + 2), radix: 16)]);
}

Uint8List _base64(String s) {
  var t = s.replaceAll(RegExp(r'\s'), '').replaceAll('-', '+').replaceAll('_', '/');
  t = t.padRight((t.length + 3) ~/ 4 * 4, '=');
  return base64.decode(t);
}

/// [b] in the encoding a script named (`hex`, `base64`, `bytes`…).
Object encodeBytes(Uint8List b, Object? output) => _out(b, output);

Object _out(Uint8List b, Object? output) => switch ('$output') {
      'hex' => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join(),
      'base64' => base64.encode(b),
      'base64url' => base64Url.encode(b).replaceAll('=', ''),
      'utf8' => utf8.decode(b, allowMalformed: true),
      'latin1' => latin1.decode(b),
      'bytes' => [...b],
      final o => throw JsHostError('badCrypto', 'Unknown output "$o": use hex, base64, base64url, utf8, latin1 or bytes'),
    };

/// AES in CBC, ECB, CTR or GCM. A `passphrase` instead of a key reads and writes OpenSSL's
/// "Salted__" format, as CryptoJS does with a string key.
Uint8List _aes(Map<String, Object?> o, {required bool encrypt}) {
  final mode = _name(o['algorithm'] ?? 'aescbc').replaceFirst('aes', '');
  var data = _bytes(o['data'], 'data');
  Uint8List key, iv;
  if (o['passphrase'] != null) {
    if (mode != 'cbc') throw JsHostError('badCrypto', 'A passphrase works with aes-cbc only');
    final pass = _bytes(o['passphrase'], 'passphrase');
    final Uint8List salt;
    if (encrypt) {
      salt = o['salt'] != null ? _bytes(o['salt'], 'salt') : _randomBytes(8);
      if (salt.length != 8) throw JsHostError('badCrypto', 'The salt is 8 bytes');
    } else {
      if (data.length < 16 || latin1.decode(data.sublist(0, 8)) != 'Salted__') {
        throw JsHostError('badCrypto', 'With a passphrase, data must start with "Salted__" (OpenSSL / CryptoJS format)');
      }
      salt = data.sublist(8, 16);
      data = data.sublist(16);
    }
    final keySize = ((o['keySize'] as num?)?.toInt() ?? 32);
    final d = evpBytesToKey(pass, salt, keySize, 16);
    key = d.key;
    iv = d.iv;
    final out = _run('cbc', key, iv, data, encrypt, o);
    return encrypt ? Uint8List.fromList([...latin1.encode('Salted__'), ...salt, ...out]) : out;
  }
  key = _bytes(o['key'], 'key');
  if (!const {16, 24, 32}.contains(key.length)) throw JsHostError('badCrypto', 'An AES key is 16, 24 or 32 bytes, not ${key.length}');
  iv = o['iv'] == null ? Uint8List(0) : _bytes(o['iv'], 'iv');
  return _run(mode, key, iv, data, encrypt, o);
}

Uint8List _run(String mode, Uint8List key, Uint8List iv, Uint8List data, bool encrypt, Map<String, Object?> o) {
  final padding = '${o['padding'] ?? 'pkcs7'}';
  try {
    switch (mode) {
      case 'cbc' || 'ecb':
        if (mode == 'cbc' && iv.length != 16) throw JsHostError('badCrypto', 'aes-cbc needs a 16-byte iv');
        final block = mode == 'cbc' ? pc.CBCBlockCipher(pc.AESEngine()) : pc.ECBBlockCipher(pc.AESEngine());
        final params = mode == 'cbc' ? pc.ParametersWithIV(pc.KeyParameter(key), iv) : pc.KeyParameter(key);
        if (padding == 'none') {
          if (data.length % 16 != 0) throw JsHostError('badCrypto', 'Without padding, data must be a multiple of 16 bytes');
          block.init(encrypt, params);
          final out = Uint8List(data.length);
          for (var i = 0; i < data.length; i += 16) {
            block.processBlock(data, i, out, i);
          }
          return out;
        }
        if (padding != 'pkcs7') throw JsHostError('badCrypto', 'padding is pkcs7 or none');
        final c = pc.PaddedBlockCipherImpl(pc.PKCS7Padding(), block)
          ..init(encrypt, pc.PaddedBlockCipherParameters(params, null));
        return c.process(data);
      case 'ctr':
        if (iv.length != 16) throw JsHostError('badCrypto', 'aes-ctr needs a 16-byte iv (the initial counter)');
        final c = pc.CTRStreamCipher(pc.AESEngine())..init(encrypt, pc.ParametersWithIV(pc.KeyParameter(key), iv));
        return c.process(data);
      case 'gcm':
        if (iv.isEmpty) throw JsHostError('badCrypto', 'aes-gcm needs an iv (usually 12 bytes)');
        final aad = o['aad'] == null ? Uint8List(0) : _bytes(o['aad'], 'aad');
        // The tag can come separately or at the end of data, as WebCrypto puts it.
        final input = !encrypt && o['tag'] != null ? Uint8List.fromList([...data, ..._bytes(o['tag'], 'tag')]) : data;
        final c = pc.GCMBlockCipher(pc.AESEngine())..init(encrypt, pc.AEADParameters(pc.KeyParameter(key), 128, iv, aad));
        return c.process(input);
    }
  } on JsHostError {
    rethrow;
  } on pc.InvalidCipherTextException {
    throw JsHostError('badCrypto', 'Decryption failed: wrong key, or the data was changed');
  } on ArgumentError catch (e) {
    throw JsHostError('badCrypto', 'Decryption failed: ${e.message}');
  } catch (e) {
    throw JsHostError('badCrypto', 'Decryption failed: wrong key, iv or padding ($e)');
  }
  throw JsHostError('badCrypto', 'Unknown algorithm "aes-$mode": use aes-cbc, aes-ecb, aes-ctr or aes-gcm');
}

/// OpenSSL's EVP_BytesToKey with MD5 and one round: what CryptoJS uses for a string key.
({Uint8List key, Uint8List iv}) evpBytesToKey(Uint8List pass, Uint8List salt, int keyLen, int ivLen) {
  final out = <int>[];
  var prev = <int>[];
  while (out.length < keyLen + ivLen) {
    prev = hashes.md5.convert([...prev, ...pass, ...salt]).bytes;
    out.addAll(prev);
  }
  return (key: Uint8List.fromList(out.sublist(0, keyLen)), iv: Uint8List.fromList(out.sublist(keyLen, keyLen + ivLen)));
}
