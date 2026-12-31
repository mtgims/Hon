import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';

// Expected values: RFC and NIST vectors, Python's hashlib, and `openssl enc`.
const _code = r'''
var extension = {
  manifest: { id: 'crypto.test', name: 'Crypto', version: '1.0.0' },
  async run(name, args) { try { return await host.crypto[name].apply(null, args); } catch (e) { return 'error ' + e.code + ': ' + e.message; } },
  async typed() {
    var b = await host.crypto.encode('hé', 'uint8array');
    var hex = await host.crypto.encode(b, 'hex');
    var sub = await host.crypto.digest('md5', new Uint8Array([0, 97, 98, 99, 0]).subarray(1, 4));
    return [b instanceof Uint8Array, Array.from(b), hex, sub];
  },
  async cryptojs() {
    // What sites built on CryptoJS send: AES.encrypt(text, passphrase).toString(), and back.
    var mine = await host.crypto.encrypt({ passphrase: 'pw', data: 'round trip ✓' });
    return [mine.slice(0, 10), await host.crypto.decrypt({ passphrase: 'pw', data: { base64: mine } })];
  },
};
''';

void main() {
  keepTimerWaiting();
  late Extension e;
  setUp(() async => e = Extension(code: _code, manifest: await Extension.readManifest(_code), cache: ExtensionCache()));
  tearDown(() => e.dispose());
  Future<Object?> run(String name, List<Object?> args) => e.call('run', [name, args]);

  test('hashes, HMAC and PBKDF2', () async {
    expect(await run('digest', ['md5', 'abc']), '900150983cd24fb0d6963f7d28e17f72');
    expect(await run('digest', ['SHA-256', 'abc']), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    expect(await run('digest', ['sha1', {'hex': '616263'}, 'base64']), 'qZk+NkcGgWq6PiVxeFDCbJzQ2J0=');
    expect((await run('digest', ['sha512', 'abc']) as String).substring(0, 32), 'ddaf35a193617abacc417349ae204131');
    expect(await run('hmac', ['sha256', 'key', 'The quick brown fox jumps over the lazy dog']),
        'f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8');
    expect(await run('pbkdf2', [
      {'algorithm': 'sha256', 'password': 'password', 'salt': 'salt', 'iterations': 1, 'length': 32},
    ]), '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b');
  });

  test('AES: CBC, ECB and CTR match OpenSSL, GCM matches NIST', () async {
    const key = {'hex': '000102030405060708090a0b0c0d0e0f'};
    expect(await run('decrypt', [
      {'algorithm': 'aes-cbc', 'key': key, 'iv': {'hex': '0f0e0d0c0b0a09080706050403020100'}, 'data': {'base64': 'Or9xt+rbvH0/kuckZaGghBf+B2bf8aeoHyWkgPyZOzI='}},
    ]), 'hello world, sixteen+');
    expect(await run('encrypt', [
      {'algorithm': 'aes-cbc', 'key': key, 'iv': {'hex': '0f0e0d0c0b0a09080706050403020100'}, 'data': 'hello world, sixteen+'},
    ]), 'Or9xt+rbvH0/kuckZaGghBf+B2bf8aeoHyWkgPyZOzI=');
    expect(await run('encrypt', [{'algorithm': 'aes-ecb', 'key': key, 'data': 'ecb'}]), '+k0/bU9WMs0LPKzidPPwmQ==');
    expect(await run('encrypt', [
      {'algorithm': 'aes-ctr', 'key': key, 'iv': {'hex': '00000000000000000000000000000001'}, 'data': 'ctr text', 'output': 'hex'},
    ]), '103261b5e1a5cc6a');
    // NIST GCM test case 2: zero key and iv, one zero block.
    const zero = {'hex': '00000000000000000000000000000000'}, iv = {'hex': '000000000000000000000000'};
    expect(await run('encrypt', [{'algorithm': 'aes-gcm', 'key': zero, 'iv': iv, 'data': zero, 'output': 'hex'}]),
        '0388dace60b6a392f328c2b971b2fe78ab6e47d42cec13bdf53a67b21257bddf');
    expect(await run('decrypt', [
      {'algorithm': 'aes-gcm', 'key': zero, 'iv': iv, 'data': {'hex': '0388dace60b6a392f328c2b971b2fe78'},
        'tag': {'hex': 'ab6e47d42cec13bdf53a67b21257bddf'}, 'output': 'hex'},
    ]), '00000000000000000000000000000000');
    expect(await run('decrypt', [
      {'algorithm': 'aes-gcm', 'key': zero, 'iv': iv, 'data': {'hex': '0388dace60b6a392f328c2b971b2fe79'}, 'tag': {'hex': 'ab6e47d42cec13bdf53a67b21257bddf'}},
    ]), startsWith('error badCrypto: Decryption failed'), reason: 'a changed byte fails the tag');
  });

  test('a passphrase reads and writes OpenSSL / CryptoJS "Salted__" data', () async {
    // echo -n hello | openssl enc -aes-256-cbc -md md5 -pass pass:secret -S 0102030405060708
    expect(await run('decrypt', [{'passphrase': 'secret', 'data': {'base64': 'U2FsdGVkX18BAgMEBQYHCN4vTQH4jGLp+Wak1VrMt48='}}]), 'hello');
    expect(await run('encrypt', [{'passphrase': 'secret', 'salt': {'hex': '0102030405060708'}, 'data': 'hello'}]),
        'U2FsdGVkX18BAgMEBQYHCN4vTQH4jGLp+Wak1VrMt48=');
    expect(await e.call('cryptojs'), ['U2FsdGVkX1', 'round trip ✓']);
  });

  test('encodings, random bytes and clear errors', () async {
    expect(await run('encode', ['héllo', 'base64']), 'aMOpbGxv');
    expect(await run('encode', [{'base64': 'aMOpbGxv'}, 'utf8']), 'héllo');
    expect(await run('encode', [{'base64': '-_8'}, 'hex']), 'fbff', reason: 'URL-safe base64 without padding');
    expect(await run('encode', [[104, 105], 'latin1']), 'hi');
    expect(await run('encode', [{'latin1': 'ÿ'}, 'bytes']), [255]);
    expect(await run('encode', ['ab', 'base64url']), 'YWI');
    expect(await run('random', [16]), matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(await run('random', [16]) != await run('random', [16]), isTrue);
    expect(await run('digest', ['crc32', 'x']), startsWith('error badCrypto: Unknown hash'));
    expect(await run('encrypt', [{'algorithm': 'aes-cbc', 'key': 'short', 'iv': 'x', 'data': 'x'}]), contains('16, 24 or 32 bytes'));
    expect(await run('decrypt', [{'passphrase': 'p', 'data': 'not salted at all'}]), contains('Salted__'));
    expect(await run('encode', [{'hex': 'zz'}, 'utf8']), contains('not hex'));
    expect(await e.call('typed'), [true, [104, 195, 169], '68c3a9', '900150983cd24fb0d6963f7d28e17f72']);
  });
}
