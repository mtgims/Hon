import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/sync_keys.dart';

String hex(List<int> b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
Uint8List unhex(String s) => Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
Uint8List text(String s) => utf8.encode(s);

// Expected values come from the standards' own vectors, or were worked out with Python's
// `cryptography` and `hashlib`.
void main() {
  group('the parts', () {
    test('signatures are those of BIP-340', () {
      final rows = [for (final l in File('test/fixtures/bip340_signing.csv').readAsLinesSync().skip(1)) l.split(',')];
      expect(rows, hasLength(8));
      for (final [_, secret, public, random, message, signature, ...] in rows) {
        final k = RelayKey.of(unhex(secret));
        expect(k.public.toUpperCase(), public);
        expect(k.sign(unhex(message), random: unhex(random)).toUpperCase(), signature);
      }
    });

    test('scrypt is that of RFC 7914, and HKDF that of RFC 5869', () {
      expect(hex(scrypt(text('password'), text('NaCl'), n: 1024, r: 8, p: 16, length: 64)),
          'fdbabe1c9d3472007856e7190d01e9fe7c6ad7cbc8237830e77376634b3731622eaf30d92e22a3886ff109279d9830dac727afb94a83ee6d8360cbdfa2cc0640');
      expect(hex(hkdfBytes(unhex('0b' * 22), unhex('000102030405060708090a0b0c'), unhex('f0f1f2f3f4f5f6f7f8f9'), 42)),
          '3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865');
    });
  });

  group('a code', () {
    test('is read however it is typed, and from its link', () {
      const shown = '0123-4567-89AB';
      for (final typed in ['0123-4567-89AB', '0123456789ab', ' o1 2 3 4567-89AB ', 'OL23-4567-89ab', 'oi23-4567-89AB']) {
        expect(LinkCode.parse(typed)?.shown, shown, reason: typed);
      }
      expect('${LinkCode.parse(shown)!.link}', 'hon://link?code=0123-4567-89AB');
      expect(LinkCode.fromLink('hon://link?code=0123-4567-89AB')?.shown, shown);
      for (final no in ['hon://add-repo?url=https://x.org', 'https://link?code=0123-4567-89AB', 'hon://link', 'hon://link?code=x', '']) {
        expect(LinkCode.fromLink(no), isNull, reason: no);
      }
    });

    test('with one character wrong is no code', () {
      const right = '0123456789AB', all = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
      for (var i = 0; i < right.length; i++) {
        for (final c in all.split('')) {
          if (c != right[i]) expect(LinkCode.parse(right.replaceRange(i, i + 1, c)), isNull, reason: '$c at $i');
        }
      }
      for (final no in ['', '0123', '0123456789ABB', '0123456789A*', '0123456789AU']) {
        expect(LinkCode.parse(no), isNull, reason: no);
      }
    });

    test('is another one each time, and always reads back', () {
      final codes = {for (var i = 0; i < 2000; i++) LinkCode.random().shown};
      expect(codes, hasLength(2000));
      expect(codes.every((c) => LinkCode.parse(c)?.shown == c), isTrue);
    });

    test('gives both devices the same key', () async {
      final key = await LinkCode.parse('0123-4567-89AB')!.key();
      expect(hex(key.bytes), '06ff0082d93e5af3adfc01d4d36700565239962b3095981f7fdce9b75203802a');
      expect((await LinkCode.fromLink('hon://link?code=0123456789ab')!.key()).bytes, key.bytes);
    });
  });

  group('what is sealed', () {
    final key = SyncKey(Uint8List.fromList([for (var i = 0; i < 32; i++) i]));

    test('has the form it is described with', () {
      const sealed = '016465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f808182837a332d271b2e5cf4c6210e5de49af48cc6ede59a79e9df3e3d36d9a7b5be74d0efdc703a42fbd358a6a6d6c992baceeabb254aaf3e70c554d01066cde0ea761dd10a0a3ee158707891545677ae015c36779ac999c4bf8c9d3872b3a6eaf96dbf0d7261e95d48ed1e85397e0d41c596bf2a159312103f507016c045e2b413f485538b95c7e22c0332b016ffa82566723fc842ecf8eaecfe0b0e5b21b0caec2f865d63744e51cb560e68315e421c0ce51d4128ff66649897b90c7930b37f11647fe396117885cf333363d2112afdc4785e3610b644fcd8ac22e24204a780438b581e51015e4443ab13c80fa61b85d0feabe86257c215ff73a3d66b0112173cf234a0c526edaf78134ed84bec1d573c0bd8';
      expect(utf8.decode(key.open(unhex(sealed), 'changes/a')!), 'Página 14');
    });

    test('opens as it was, whatever its size, and shows only roughly how long it is', () {
      final sizes = <int, int>{};
      for (final n in [0, 1, 251, 252, 253, 4091, 4092, 4093, 45000, 200000]) {
        final data = Uint8List.fromList([for (var i = 0; i < n; i++) i * 7 % 256]), sealed = key.seal(data, 'x');
        expect(key.open(sealed, 'x'), data, reason: '$n bytes');
        sizes[n] = sealed.length;
      }
      expect(sizes[0], sizes[252]);
      expect(sizes, {0: 305, 1: 305, 251: 305, 252: 305, 253: 561, 4091: 4145, 4092: 4145, 4093: 8241, 45000: 45105, 200000: 200753});
      expect(key.seal(text('same'), 'x'), isNot(key.seal(text('same'), 'x')));
    });

    test("doesn't open with another key, as something else, or changed anywhere", () {
      final sealed = key.seal(text('Page 14'), 'changes/a');
      expect(SyncKey.random().open(sealed, 'changes/a'), isNull);
      expect(key.open(sealed, 'changes/b'), isNull);
      for (var i = 0; i < sealed.length; i++) {
        expect(key.open(Uint8List.fromList(sealed)..[i] ^= 1, 'changes/a'), isNull, reason: 'byte $i');
      }
      for (var n = 0; n < sealed.length; n++) {
        expect(key.open(Uint8List.sublistView(sealed, 0, n), 'changes/a'), isNull, reason: 'cut at $n');
      }
      expect(key.open(Uint8List.fromList([...sealed, 0]), 'changes/a'), isNull);
    });

    test('goes to relays under a name that is not the key', () {
      expect(key.relay.public, 'a89ed0df564cfa8ae722c1ca1bfa369c8e45452031e4fc726ce5729fe0ee66bb');
    });
  });

  group("a device's own keys", () {
    final a = DeviceKey(unhex('7'.padLeft(64, '0'))), b = DeviceKey(unhex('b7e151628aed2a6abf7158809cf4f3c762e7160f38b4da56a784d9045190cfef'));

    test('give two devices a key no third one has', () {
      expect(a.public, '025cbdf0646e5db4eaa398f365f2ea7a0e3d419b7e0330e39ce92bddedcac4f9bc');
      expect(b.public, '02dff1d77f2a671c5f36183726db2341be58feae1da2deced843240f7b502ba659');
      expect(hex(a.shared(b.public).bytes), '6776538dcf643fe0161437cc13d47fbe6d1fba1373377576149b5de60337072d');
      expect(b.shared(a.public).bytes, a.shared(b.public).bytes);
      final removed = DeviceKey.random(), sealed = a.shared(b.public).seal(text('new key'), 'key');
      expect(b.shared(a.public).open(sealed, 'key'), text('new key'));
      expect(removed.shared(a.public).open(sealed, 'key'), isNull);
      expect(removed.shared(b.public).open(sealed, 'key'), isNull);
    });

    test("refuse what isn't a key", () {
      for (final no in ['', '00', 'zz', '02', '02${'f' * 64}', '02${'0' * 63}5', '04${'1' * 128}', a.public.substring(2)]) {
        expect(() => a.shared(no), throwsFormatException, reason: no);
      }
      expect(() => DeviceKey(Uint8List(32)), throwsArgumentError);
    });
  });

  test('keys are kept in the keyring, and are never in words', () async {
    final secrets = Secrets(null);
    expect(SyncKeys.of(secrets), isNull);
    final keys = SyncKeys(SyncKey.random(), DeviceKey.random(), [SyncKey.random(), SyncKey.random()]);
    await keys.save(secrets);
    final back = SyncKeys.of(secrets)!;
    expect([for (final k in back.old) hex(k.bytes)], [for (final k in keys.old) hex(k.bytes)]);
    expect((back.shared.bytes, back.device.public).toString(), (keys.shared.bytes, keys.device.public).toString());
    for (final o in [keys, keys.shared, keys.device, keys.shared.relay]) {
      expect('$o', isNot(anyOf(contains(hex(keys.shared.bytes)), contains(hex(keys.device.secret)))));
    }
    await secrets.set('sync.keys', 'damaged');
    expect(SyncKeys.of(secrets), isNull);
    await SyncKeys.forget(secrets);
    expect(secrets['sync.keys'], isEmpty);
  });
}
