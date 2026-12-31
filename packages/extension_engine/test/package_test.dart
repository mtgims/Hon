import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:extension_engine/src/zip.dart';
import 'package:test/test.dart';

const code = r'''
var extension = {
  manifest: { id: 'packed.site', name: 'Packed', version: '1.0.0' },
  async read(path, output) {
    try { return await host.files.read(path, output); } catch (e) { return [e.code, e.message]; }
  },
  list() { return host.files.list(); },
};
''';

// A 1x1 PNG.
final png = base64.decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAwS2OUAAAAABJRU5ErkJggg==');

Uint8List bytes(String s) => utf8.encode(s);

Matcher refused(String text) =>
    throwsA(isA<ExtensionException>().having((e) => e.code, 'code', 'load').having((e) => e.message, 'message', contains(text)));

void main() {
  keepTimerWaiting();
  final package = ExtensionPackage(code,
      icon: png, iconType: 'png', files: {'tags.json': bytes('{"genre":[1,2]}'), 'dir/note.txt': bytes('é'), 'raw.bin': Uint8List.fromList([0, 255])});

  test('a package goes to a .honx and back, the same bytes every time', () async {
    final file = package.encode();
    expect(ExtensionPackage.isZip(file), isTrue);
    expect(package.encode(), file);
    final back = ExtensionPackage.fromBytes(file);
    expect(back.code, code);
    expect(back.files.keys, unorderedEquals(['tags.json', 'dir/note.txt', 'raw.bin']));
    expect(back.files['raw.bin'], [0, 255]);
    expect(back.icon, png);
    final m = await back.readManifest();
    expect(m['id'], 'packed.site');
    expect(m['icon'], startsWith('data:image/png;base64,'));
  });

  test('a plain .js file is a package without files', () async {
    final p = ExtensionPackage.fromBytes(bytes(code));
    expect(p.code, code);
    expect(p.packed, isFalse);
    expect((await p.readManifest())['icon'], isNull);
  });

  test('the zip tools read ours, and we read theirs', () async {
    final dir = await Directory.systemTemp.createTemp('honx');
    addTearDown(() => dir.delete(recursive: true));
    final ours = File('${dir.path}/ours.honx')..writeAsBytesSync(package.encode());
    // Windows runners don't always have unzip; their own tar (bsdtar) reads zips.
    final test = Platform.isWindows ? await Process.run('tar', ['-tf', ours.path]) : await Process.run('unzip', ['-t', ours.path]);
    expect(test.exitCode, 0, reason: '${test.stdout}');

    final src = Directory('${dir.path}/src')..createSync();
    File('${src.path}/extension.js').writeAsStringSync(code);
    File('${src.path}/files/big.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('abc' * 10000);
    // Windows has no zip command; its own tar (bsdtar) writes zips.
    final zipped = Platform.isWindows
        ? await Process.run('tar', ['--format', 'zip', '-cf', '../theirs.honx', '.'], workingDirectory: src.path)
        : await Process.run('zip', ['-r', '-X', '../theirs.honx', '.'], workingDirectory: src.path);
    expect(zipped.exitCode, 0, reason: '${zipped.stderr}');
    final theirs = ExtensionPackage.fromBytes(File('${dir.path}/theirs.honx').readAsBytesSync());
    expect(utf8.decode(theirs.files['big.txt']!), 'abc' * 10000);
    expect(ExtensionPackage.fromDirectory(src).encode(), ExtensionPackage.fromBytes(ExtensionPackage.fromDirectory(src).encode()).encode());
  });

  test('what a package may not hold', () {
    Uint8List zip(Map<String, String> files) => writeZip({for (final e in files.entries) e.key: bytes(e.value)});
    expect(() => ExtensionPackage.fromBytes(zip({'files/a': '1'})), refused('no extension.js'));
    expect(() => ExtensionPackage.fromBytes(zip({'extension.js': code, 'lib/x.js': ''})), refused('not "lib/x.js"'));
    expect(() => ExtensionPackage.fromBytes(zip({'extension.js': code, 'files/../x': ''})), refused('named "files/../x"'));
    expect(() => ExtensionPackage.fromBytes(zip({'extension.js': code, '/etc/x': ''})), refused('named "/etc/x"'));
    expect(() => ExtensionPackage.fromBytes(zip({'extension.js': code, 'icon.png': '', 'icon.webp': ''})), refused('more than one icon'));
    expect(() => ExtensionPackage.fromBytes(Uint8List.fromList([0xff, 0xfe, 0])), refused('neither'));
    // What tar writes: names that start with "./".
    expect(ExtensionPackage.fromBytes(zip({'./extension.js': code, './files/a.txt': 'x'})).files.keys, ['a.txt']);
    expect(() => ExtensionPackage.fromBytes(zip({'./extension.js': code, './../x': ''})), refused('named "../x"'));
    // What a Mac adds is left out.
    expect(ExtensionPackage.fromBytes(zip({'extension.js': code, '__MACOSX/._extension.js': '', 'files/.DS_Store': ''})).files, isEmpty);
  });

  test('broken and oversized zips are refused before they are unpacked', () {
    final good = writeZip({'extension.js': bytes(code), 'files/zeros': Uint8List(100000)});
    // Claim the 100 KB of zeros are 10 bytes: inflating must stop there.
    final lying = Uint8List.fromList(good);
    final d = ByteData.sublistView(lying);
    final dir = d.getUint32(lying.length - 6, Endian.little);
    final second = dir + 46 + 'extension.js'.length;
    d.setUint32(second + 24, 10, Endian.little);
    expect(() => ExtensionPackage.fromBytes(lying), refused('larger than it says'));

    final damaged = Uint8List.fromList(good);
    damaged[50] ^= 1; // inside extension.js's data
    expect(() => ExtensionPackage.fromBytes(damaged), refused('extension.js'));

    expect(() => readZip(good, maxTotal: 50000), throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('more than'))));
    expect(() => readZip(good, maxEntries: 1), throwsFormatException);
    expect(() => ExtensionPackage.fromBytes(Uint8List.sublistView(good, 0, good.length - 30)), refused("can't be read"));
  });

  test('host.files reads the package\'s files', () async {
    final e = Extension(code: package.code, manifest: await package.readManifest(), cache: ExtensionCache(), files: package.files);
    addTearDown(e.dispose);
    expect(await e.call('list'), ['dir/note.txt', 'raw.bin', 'tags.json']);
    expect(await e.call('read', ['dir/note.txt']), 'é');
    expect(await e.call('read', ['tags.json', 'json']), {'genre': [1, 2]});
    expect(await e.call('read', ['raw.bin', 'bytes']), [0, 255]);
    expect(await e.call('read', ['raw.bin', 'hex']), '00ff');
    expect(await e.call('read', ['dir/note.txt', 'json']), ['badJson', startsWith('dir/note.txt is not JSON')]);
    expect(await e.call('read', ['nope.txt']), ['noFile', 'The extension has no file nope.txt']);
  });

  test('a repo can serve a package', () async {
    final file = package.encode();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final index = jsonEncode({
      'extensions': [
        {'id': 'packed.site', 'version': '1.0.0', 'url': 'packed.honx', 'sha256': sha256.convert(file).toString()},
      ],
    });
    server.listen((r) {
      switch (r.uri.path) {
        case '/index.json':
          r.response.add(bytes(index));
        case '/packed.honx':
          r.response.add(file);
        default:
          r.response.statusCode = 404;
      }
      r.response.close();
    });
    final client = RepoClient();
    final repo = await client.fetch('http://127.0.0.1:${server.port}/');
    final d = await client.download(repo.extensions.single);
    expect(d.bytes, file);
    expect(d.package.files['tags.json'], isNotNull);
    expect(d.manifest['icon'], startsWith('data:image/png'));
  });
}
