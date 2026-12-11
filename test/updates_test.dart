import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:extension_engine/ed25519.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/updates.dart';
import 'package:hon/core/win_spawn.dart';
import 'package:path/path.dart' as p;

final _hasOpenssl = () {
  try {
    return Process.runSync('openssl', ['version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}();

/// A throwaway Ed25519 key, made with OpenSSL, that signs like the release script.
class _Key {
  final String pem, public;
  _Key(this.pem, this.public);
  static Future<_Key> create(Directory dir) async {
    final pem = p.join(dir.path, 'k.pem');
    await Process.run('openssl', ['genpkey', '-algorithm', 'ed25519', '-out', pem]);
    final der = (await Process.run('openssl', ['pkey', '-in', pem, '-pubout', '-outform', 'DER'], stdoutEncoding: null)).stdout as List<int>;
    return _Key(pem, base64.encode(der.sublist(der.length - 32)));
  }

  Future<String> sign(List<int> data, Directory dir) async {
    final f = File(p.join(dir.path, 'm-${DateTime.now().microsecondsSinceEpoch}'));
    await f.writeAsBytes(data);
    final r = await Process.run('openssl', ['pkeyutl', '-sign', '-inkey', pem, '-rawin', '-in', f.path], stdoutEncoding: null);
    return base64.encode(r.stdout as List<int>);
  }
}

String _manifest(String version, Map<String, List<int>> files, {String app = 'hon'}) => jsonEncode({
      'app': app,
      'version': version,
      'date': '2026-12-24',
      'changes': [
        {'kind': 'Added', 'items': ['Something new']}
      ],
      'files': [
        for (final e in files.entries) {'name': e.key, 'size': e.value.length, 'sha256': '${sha256.convert(e.value)}'}
      ],
    });

/// Serves files from a map; the map can change between requests.
class _Server {
  final HttpServer http;
  final Map<String, List<int>> files;
  final requests = <String>[];
  _Server(this.http, this.files);
  static Future<_Server> start() async {
    final s = _Server(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), {});
    s.http.listen((req) async {
      final name = req.uri.pathSegments.last;
      s.requests.add(name);
      final body = s.files[name];
      if (body == null) {
        req.response.statusCode = 404;
      } else {
        req.response.contentLength = body.length;
        req.response.add(body);
      }
      await req.response.close();
    });
    return s;
  }

  String get base => 'http://127.0.0.1:${http.port}/rel/';
}

class _FakeTarget extends UpdateTarget {
  final Directory dir;
  _FakeTarget(this.dir);
  String? blockedWith;
  bool isMetered = false, isSilent = true, closes = true;
  final installs = <bool>[];
  File? prepared;

  @override
  String? get asset => 'hon-test.bin';
  @override
  Future<String?> blocked() async => blockedWith;
  @override
  Future<String?> tidy(String current) async => null;
  @override
  Future<File> downloadFile() async => File(p.join(dir.path, 'dl.bin'));
  @override
  Future<void> prepare(File file, UpdateManifest m) async => prepared = await file.copy(p.join(dir.path, 'staged.bin'));
  @override
  Future<bool> silent() async => isSilent;
  @override
  Future<bool> metered() async => isMetered;
  @override
  bool get onClose => closes;
  @override
  Future<String?> install({required bool restart}) async {
    installs.add(restart);
    return null;
  }
}

void main() {
  windowsAndAppImage();

  group('Ed25519', () {
    test('RFC 8032 test vectors', () {
      expect(
          ed25519Verify(
              hexBytes('d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a'),
              [],
              hexBytes('e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b')),
          isTrue);
      expect(
          ed25519Verify(
              hexBytes('3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c'),
              [0x72],
              hexBytes('92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00')),
          isTrue);
    });

    // Made with: openssl pkeyutl -sign -rawin, message "hello update".
    final pk = hexBytes('f4b6cf05b53584f18b98557ca9825726e1ce68db6d2c99d916f5b2d77f9be443');
    final sig = hexBytes('93b241b0e8d96820d22a9abe168930a7d9354a0fbf2cdbcb71ded27ee9badcf4f066702f2534cbf1e0f4bc5b5dac2f1d4c3fa89e0b28fdc93e293a627c29b90e');

    test('accepts an OpenSSL signature and refuses any change', () {
      expect(ed25519Verify(pk, utf8.encode('hello update'), sig), isTrue);
      expect(ed25519Verify(pk, utf8.encode('hello updatE'), sig), isFalse);
      final bent = [...sig]..[10] ^= 1;
      expect(ed25519Verify(pk, utf8.encode('hello update'), bent), isFalse);
      final otherKey = [...pk]..[0] ^= 1;
      expect(ed25519Verify(otherKey, utf8.encode('hello update'), sig), isFalse);
      expect(ed25519Verify(pk.sublist(1), utf8.encode('hello update'), sig), isFalse);
    });

    test('refuses a non-canonical S (S + L)', () {
      final l = (BigInt.one << 252) + BigInt.parse('27742317777372353535851937790883648493');
      var s = BigInt.zero;
      for (var i = 63; i >= 32; i--) {
        s = (s << 8) | BigInt.from(sig[i]);
      }
      s += l;
      final bytes = [for (var i = 0; i < 32; i++) ((s >> (8 * i)) & BigInt.from(255)).toInt()];
      expect(ed25519Verify(pk, utf8.encode('hello update'), [...sig.sublist(0, 32), ...bytes]), isFalse);
    });
  });

  test('release file names never change (installed copies look for them)', () {
    expect(ReleaseFiles.android(Abi.androidArm64), 'hon-android-arm64-v8a.apk');
    expect(ReleaseFiles.android(Abi.androidArm), 'hon-android-armeabi-v7a.apk');
    expect(ReleaseFiles.android(Abi.androidX64), 'hon-android-x86_64.apk');
    expect(ReleaseFiles.android(Abi.linuxX64), isNull);
    expect(ReleaseFiles.linuxTar, 'hon-linux-x64.tar.gz');
    expect(ReleaseFiles.appImage, 'hon-linux-x64.AppImage');
    expect(ReleaseFiles.windowsZip, 'hon-windows-x64.zip');
    expect(ReleaseFiles.windowsSetup, 'hon-windows-x64-setup.exe');
    expect(ReleaseFiles.ios, 'hon-ios.ipa');
    expect(trustedUpdateKeys, isNotEmpty);
    for (final k in trustedUpdateKeys) {
      expect(base64.decode(k), hasLength(32));
    }
  });

  test('update options exist, and builds made in tests do not update themselves', () {
    final s = Settings();
    expect(s.s('update.mode'), 'ask');
    expect(s.s('update.url'), defaultUpdateUrl);
    expect(s.s('update.every'), '24');
    expect(updatesBuilt, isFalse);
  });

  group('signed manifest', skip: !_hasOpenssl, () {
    late Directory tmp;
    late _Key key;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('upd');
      key = await _Key.create(tmp);
    });
    tearDown(() => tmp.delete(recursive: true));

    test('is read only with a good signature from a trusted key', () async {
      final json = utf8.encode(_manifest('1.2.0', {'hon-linux-x64.tar.gz': [1, 2, 3]}));
      final sig = await key.sign(json, tmp);
      final m = UpdateManifest.verify(json, sig, [key.public]);
      expect(m.version, '1.2.0');
      expect(m.files['hon-linux-x64.tar.gz']!.size, 3);
      expect(m.release.groups.single.items, ['Something new']);

      final other = await _Key.create(Directory(await tmp.createTemp().then((d) => d.path)));
      expect(() => UpdateManifest.verify(json, sig, [other.public]), throwsA(isA<UpdateException>()));
      expect(() => UpdateManifest.verify([...json, 32], sig, [key.public]), throwsA(isA<UpdateException>()));
      expect(() => UpdateManifest.verify(json, 'not base64!', [key.public]), throwsA(isA<UpdateException>()));
    });

    test('refuses other apps and file names with paths, even when signed', () async {
      for (final text in [
        _manifest('1.2.0', {'a': [1]}, app: 'other'),
        _manifest('1.2.0', {'../x': [1]}),
        _manifest('one', {'a': [1]}),
      ]) {
        final json = utf8.encode(text);
        expect(() => UpdateManifest.verify(json, '', [key.public]), throwsA(isA<UpdateException>()));
        final good = await key.sign(json, tmp);
        expect(() => UpdateManifest.verify(json, good, [key.public]), throwsA(isA<UpdateException>()));
      }
    });
  });

  group('Updater', skip: !_hasOpenssl, () {
    late Directory tmp;
    late _Key key;
    late _Server server;
    late Settings settings;
    late _FakeTarget target;
    late Updater u;
    final payload = List<int>.generate(300000, (i) => i * 7 % 251);

    Future<void> publish(String version, {List<int>? body, List<int>? listed}) async {
      final json = utf8.encode(_manifest(version, {'hon-test.bin': listed ?? body ?? payload}));
      server.files
        ..['update.json'] = json
        ..['update.json.sig'] = utf8.encode(await key.sign(json, tmp))
        ..['hon-test.bin'] = body ?? payload;
    }

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('upd');
      key = await _Key.create(tmp);
      server = await _Server.start();
      settings = Settings()
        ..set('update.url', server.base)
        ..set('update.mode', 'auto');
      target = _FakeTarget(tmp);
      u = Updater(Net(), settings, target, keys: [key.public]);
      u.current = '1.0.0';
    });
    tearDown(() async {
      u.dispose();
      await server.http.close(force: true);
      await tmp.delete(recursive: true);
    });

    test('nothing is checked before the running version is known', () async {
      await publish('1.1.0');
      final early = Updater(Net(), settings, target, keys: [key.public]);
      addTearDown(early.dispose);
      await early.resumed();
      await early.check(manual: true);
      expect(server.requests, isEmpty);
      expect(early.phase, UpdatePhase.idle);
    });

    test('a folder works as the update address, signature and all', () async {
      await publish('1.1.0');
      final dir = Directory(p.join(tmp.path, 'mirror'))..createSync();
      server.files.forEach((name, body) => File(p.join(dir.path, name)).writeAsBytesSync(body));
      settings.set('update.url', dir.path);
      await u.check(manual: true);
      expect(u.phase, UpdatePhase.ready);
      expect(await target.prepared!.readAsBytes(), payload);
      expect(server.requests, isEmpty);

      File(p.join(dir.path, 'update.json.sig')).writeAsStringSync(base64.encode(List.filled(64, 1)));
      await u.check(manual: true);
      expect(u.error, contains('not signed'));
    });

    test('up to date: nothing is downloaded', () async {
      await publish('1.0.0');
      await u.check();
      expect(u.phase, UpdatePhase.upToDate);
      expect(server.requests, ['update.json', 'update.json.sig']);
      expect(u.lastChecked, isNotNull);
    });

    test('automatic: downloads, checks, prepares and schedules the install', () async {
      await publish('1.1.0');
      await u.check();
      expect(u.phase, UpdatePhase.ready);
      expect(await target.prepared!.readAsBytes(), payload);
      expect(target.installs, [false]); // swap when the app closes, no restart
      expect(u.scheduled, isTrue);
      expect(u.wantsAttention, isFalse);
    });

    test('ask: tells, downloads only when the user does, then waits for them to install', () async {
      settings.set('update.mode', 'ask');
      await publish('1.1.0');
      await u.check();
      expect(u.phase, UpdatePhase.available);
      expect(server.requests, isNot(contains('hon-test.bin')));
      expect(u.wantsAttention, isTrue);
      await u.download(manual: true);
      expect(u.phase, UpdatePhase.ready);
      expect(target.installs, isEmpty);
      expect(u.wantsAttention, isTrue);
      await u.install(restart: false);
      expect(target.installs, [false]);
    });

    test('a stored mode that is gone falls back to asking', () async {
      settings.set('update.mode', 'notify');
      expect(settings.s('update.mode'), 'ask');
    });

    test('a file that does not match the signed hash is refused and removed', () async {
      await publish('1.1.0', body: [...payload]..[5] ^= 1, listed: payload);
      await u.check();
      expect(u.phase, UpdatePhase.available);
      expect(u.error, contains('does not match'));
      expect(target.prepared, isNull);
      expect(await (await target.downloadFile()).exists(), isFalse);
      expect(await File('${(await target.downloadFile()).path}.part').exists(), isFalse);
    });

    test('a file larger than listed is cut off', () async {
      await publish('1.1.0', body: [...payload, 1, 2, 3], listed: payload);
      await u.check();
      expect(u.phase, UpdatePhase.available);
      expect(u.error, contains('larger'));
      expect(target.prepared, isNull);
    });

    test('a bad signature stops everything, quietly unless asked', () async {
      await publish('1.1.0');
      server.files['update.json.sig'] = utf8.encode(await key.sign(utf8.encode('something else'), tmp));
      await u.check();
      expect(u.phase, UpdatePhase.idle);
      expect(u.offer, isNull);
      expect(u.error, contains('not signed'));
      expect(u.errorShown, isFalse);
      expect(server.requests, isNot(contains('hon-test.bin')));
      await u.check(manual: true);
      expect(u.errorShown, isTrue);
    });

    test('a skipped version is not offered by itself, but is when asked', () async {
      settings.set('update.skip', '1.1.0');
      await publish('1.1.0');
      await u.check();
      expect(u.phase, UpdatePhase.available);
      expect(target.prepared, isNull);
      expect(u.wantsAttention, isFalse);
      await u.check(manual: true);
      expect(settings.raw('update.skip'), isNull);
      expect(u.phase, UpdatePhase.ready);
    });

    test('waits for Wi-Fi unless allowed on mobile data', () async {
      target.isMetered = true;
      await publish('1.1.0');
      await u.check();
      expect(u.waitingForWifi, isTrue);
      expect(u.phase, UpdatePhase.available);
      settings.set('update.metered', true);
      await u.download();
      expect(u.phase, UpdatePhase.ready);
    });

    test('a copy that cannot replace itself only tells', () async {
      target.blockedWith = 'read-only';
      u.blockedReason = await target.blocked();
      await publish('1.1.0');
      await u.check();
      expect(u.phase, UpdatePhase.available);
      expect(server.requests, isNot(contains('hon-test.bin')));
      expect(u.wantsAttention, isTrue, reason: 'even in automatic mode, the user is told');
    });

    test('Android-like: no silent install means the user starts it', () async {
      target
        ..closes = false
        ..isSilent = false;
      await publish('1.1.0');
      await u.check();
      expect(u.phase, UpdatePhase.ready);
      expect(u.needsUser, isTrue);
      expect(u.wantsAttention, isTrue);
      await u.hidden();
      expect(target.installs, isEmpty);
      await u.install();
      expect(target.installs, [true]);
      expect(u.phase, UpdatePhase.installing);
      u.installResult('cancelled', '');
      expect(u.phase, UpdatePhase.ready);
      expect(u.error, isEmpty);
    });

    test('Android-like: silent installs wait until the app is left', () async {
      target
        ..closes = false
        ..isSilent = true;
      await publish('1.1.0');
      await u.check();
      expect(target.installs, isEmpty);
      await u.hidden();
      expect(target.installs, [true]);
    });

    test('checks only when due, and never when off', () async {
      await publish('1.0.0');
      settings.set('update.checked', DateTime.now().subtract(const Duration(hours: 2)).toIso8601String());
      await u.start('1.0.0');
      expect(server.requests, isEmpty);
      settings.set('update.checked', DateTime.now().subtract(const Duration(hours: 25)).toIso8601String());
      await u.resumed();
      expect(server.requests, hasLength(2));
      settings
        ..set('update.mode', 'off')
        ..set('update.checked', null);
      await u.resumed();
      expect(server.requests, hasLength(2));
    });
  });

  group('Linux folder swap', () {
    late Directory tmp;
    late String bundle;

    /// A release folder as build_release.sh makes it.
    Future<void> makeBundle(String dir, String version, {String program = '#!/bin/sh\n'}) async {
      await Directory(p.join(dir, 'data', 'flutter_assets')).create(recursive: true);
      await Directory(p.join(dir, 'lib')).create(recursive: true);
      await File(p.join(dir, 'data', 'flutter_assets', 'pubspec.yaml')).writeAsString('name: x\nversion: $version+3\n');
      final exe = File(p.join(dir, 'hon'));
      await exe.writeAsString(program);
      await Process.run('chmod', ['755', exe.path]);
    }

    Future<File> tarball(String version, {String program = '#!/bin/sh\n'}) async {
      final src = p.join(tmp.path, 'src-$version');
      await makeBundle(p.join(src, 'hon'), version, program: program);
      final out = File(p.join(tmp.path, 'up-$version.tar.gz'));
      await Process.run('tar', ['-czf', out.path, '-C', src, 'hon']);
      return out;
    }

    UpdateManifest m(String v) => UpdateManifest(v, null, const [], const {});

    Future<void> runHelper(List<String> args) async {
      final r = await Process.run('/bin/sh', ['-c', linuxSwapScript, 'hon-update', ...args]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('swap');
      bundle = p.join(tmp.path, 'apps', 'hon');
      await makeBundle(bundle, '1.0.0');
    });
    tearDown(() => tmp.delete(recursive: true));

    test('unpacks, checks, then swaps once nothing runs from the folder', () async {
      final t = LinuxTarget(p.join(bundle, 'hon'), keep: () => [], spawn: runHelper);
      expect(await t.blocked(), isNull);
      final dl = await t.downloadFile();
      await (await tarball('1.1.0')).copy(dl.path);
      await t.prepare(dl, m('1.1.0'));
      expect(await dl.exists(), isFalse);
      expect(await t.tidy('1.0.0'), '1.1.0'); // kept: newer than what runs
      expect(await t.install(restart: false), isNull);
      expect(await File(p.join(bundle, 'data', 'flutter_assets', 'pubspec.yaml')).readAsString(), contains('1.1.0'));
      expect(await File(p.join(t.previous, 'data', 'flutter_assets', 'pubspec.yaml')).readAsString(), contains('1.0.0'));
      expect(await Directory(t.staged).exists(), isFalse);
    });

    test('waits while the program is running, and starts the new one when asked', () async {
      // A real program running from the folder: a copy of sleep under the app's name.
      await File('/bin/sleep').copy(p.join(bundle, 'hon'));
      await Process.run('chmod', ['755', p.join(bundle, 'hon')]);
      final started = p.join(tmp.path, 'started');
      final t = LinuxTarget(p.join(bundle, 'hon'), keep: () => [], spawn: runHelper);
      final dl = await t.downloadFile();
      await (await tarball('1.1.0', program: '#!/bin/sh\ntouch "$started"\n')).copy(dl.path);
      await t.prepare(dl, m('1.1.0'));
      final running = await Process.start(p.join(bundle, 'hon'), ['2']);
      final clock = Stopwatch()..start();
      await File(p.join(tmp.path, 'apps', '.hon.restart')).writeAsString('');
      await runHelper([bundle, t.staged, t.previous, p.join(tmp.path, 'apps', '.hon.restart'), p.join(tmp.path, 'apps', '.hon.lock'), 'hon']);
      expect(clock.elapsed, greaterThan(const Duration(milliseconds: 1500)));
      expect(await running.exitCode, 0);
      expect(await File(started).exists(), isTrue);
      expect(await File(p.join(tmp.path, 'apps', '.hon.restart')).exists(), isFalse);
    });

    test('refuses a build that is not the version it was signed as', () async {
      final t = LinuxTarget(p.join(bundle, 'hon'), keep: () => []);
      final dl = await t.downloadFile();
      await (await tarball('1.1.0')).copy(dl.path);
      await expectLater(t.prepare(dl, m('1.2.0')), throwsA(isA<UpdateException>()));
      expect(await Directory(t.staged).exists(), isFalse);
      expect(await dl.exists(), isFalse);
    });

    test('an older prepared version is cleaned away', () async {
      final t = LinuxTarget(p.join(bundle, 'hon'), keep: () => []);
      await makeBundle(t.staged, '0.9.0');
      expect(await t.tidy('1.0.0'), isNull);
      expect(await Directory(t.staged).exists(), isFalse);
    });

    test('will not replace a folder that holds the library or settings', () async {
      final t = LinuxTarget(p.join(bundle, 'hon'), keep: () => [p.join(bundle, 'Library')]);
      expect(await t.blocked(), contains('inside Hon'));
    });

    test('says so when it cannot write next to its folder', () async {
      final parent = p.dirname(bundle);
      await Process.run('chmod', ['555', parent]);
      addTearDown(() => Process.run('chmod', ['755', parent]));
      final t = LinuxTarget(p.join(bundle, 'hon'), keep: () => []);
      expect(await t.blocked(), contains("can't write"));
    }, skip: !Platform.isLinux || Platform.environment['USER'] == 'root');

    test('not a release folder: no self-update', () async {
      await Directory(p.join(bundle, 'data')).delete(recursive: true);
      final t = LinuxTarget(p.join(bundle, 'hon'), keep: () => []);
      expect(await t.blocked(), contains('release folder'));
    });
  }, skip: !Platform.isLinux);
}

/// A release folder as the Windows build makes it.
Future<void> _windowsBundle(String dir, String version, {List<int>? program}) async {
  await Directory(p.join(dir, 'data', 'flutter_assets')).create(recursive: true);
  await File(p.join(dir, 'data', 'flutter_assets', 'pubspec.yaml')).writeAsString('name: x\nversion: $version+3\n');
  await File(p.join(dir, 'hon.exe')).writeAsBytes(program ?? [0x4d, 0x5a]);
  await File(p.join(dir, 'flutter_windows.dll')).writeAsString('');
}

/// The portable zip: one Hon folder at the top.
Future<File> _windowsZip(Directory tmp, String version, {List<int>? program, Map<String, String> extra = const {}}) async {
  final src = Directory(p.join(tmp.path, 'zip-src-$version', 'Hon'));
  await _windowsBundle(src.path, version, program: program);
  final a = Archive();
  await for (final e in src.list(recursive: true)) {
    if (e is File) a.addFile(ArchiveFile.bytes('Hon/${p.relative(e.path, from: src.path).replaceAll(r'\', '/')}', await e.readAsBytes()));
  }
  extra.forEach((name, text) => a.addFile(ArchiveFile.string(name, text)));
  final out = File(p.join(tmp.path, 'up-$version.zip'));
  await out.writeAsBytes(ZipEncoder().encode(a));
  return out;
}

UpdateManifest _m(String v) => UpdateManifest(v, null, const [], const {});

void windowsAndAppImage() {
  group('Windows zip', () {
    late Directory tmp;
    late String bundle;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('win');
      bundle = p.join(tmp.path, 'apps', 'Hon');
      await _windowsBundle(bundle, '1.0.0');
    });
    tearDown(() => tmp.delete(recursive: true));

    test('unpacks and checks the zip, then stages it next to the folder', () async {
      final t = WindowsZipTarget(p.join(bundle, 'hon.exe'), keep: () => []);
      final dl = await t.downloadFile();
      await (await _windowsZip(tmp, '1.1.0')).copy(dl.path);
      await t.prepare(dl, _m('1.1.0'));
      expect(await File(p.join(t.staged, 'hon.exe')).exists(), isTrue);
      expect(await t.tidy('1.0.0'), '1.1.0');
      expect(await t.tidy('1.1.0'), isNull);
      expect(await Directory(t.staged).exists(), isFalse);
    });

    test('refuses the wrong version, a missing program and paths out of the folder', () async {
      final t = WindowsZipTarget(p.join(bundle, 'hon.exe'), keep: () => []);
      for (final (zip, version) in [
        (await _windowsZip(tmp, '1.1.0'), '1.2.0'),
        (await _windowsZip(tmp, '1.3.0', extra: {'../evil.txt': 'x'}), '1.3.0'),
      ]) {
        final dl = await t.downloadFile();
        await zip.copy(dl.path);
        await expectLater(t.prepare(dl, _m(version)),
            throwsA(isA<UpdateException>().having((e) => e.message, 'message', anyOf(contains('says it is'), contains('outside')))));
        expect(await Directory(t.staged).exists(), isFalse);
        expect(await File(p.join(tmp.path, 'apps', 'evil.txt')).exists(), isFalse);
      }
      final dl = await t.downloadFile();
      final zip = await _windowsZip(tmp, '1.4.0');
      final a = ZipDecoder().decodeBytes(await zip.readAsBytes());
      final b = Archive();
      for (final f in a.files.where((f) => !f.name.endsWith('flutter_windows.dll'))) {
        b.addFile(f);
      }
      await dl.writeAsBytes(ZipEncoder().encode(b));
      await expectLater(t.prepare(dl, _m('1.4.0')), throwsA(isA<UpdateException>()));
    });

    test('portable data inside the folder moves along; a library elsewhere in it blocks', () async {
      final data = p.join(bundle, portableData);
      final ok = WindowsZipTarget(p.join(bundle, 'hon.exe'), keep: () => [p.join(data, 'Library'), data, p.join(data, 'cache')]);
      expect(await ok.blocked(), isNull);
      final bad = WindowsZipTarget(p.join(bundle, 'hon.exe'), keep: () => [p.join(bundle, 'Library')]);
      expect(await bad.blocked(), contains('inside Hon'));
    });

    test('the helper gets the folders, the data folder name and a lock per folder', () async {
      List<String>? got;
      final t = WindowsZipTarget(p.join(bundle, 'hon.exe'), keep: () => [], spawn: (script, args) async => got = args);
      await Directory(t.staged).create();
      expect(await t.install(restart: false), isNull);
      expect(got!.take(6), ['swap', p.join(bundle, 'hon.exe'), t.staged, t.previous, t.marker, portableData]);
      expect(got!.last, startsWith('HonUpdate-'));
    });
  });

  group('Windows installer', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('setup'));
    tearDown(() => tmp.delete(recursive: true));

    test('keeps the newest prepared installer, removes the rest', () async {
      List<String>? got;
      final t = WindowsSetupTarget(p.join(tmp.path, 'app', 'hon.exe'), tmp.path, spawn: (s, a) async => got = a);
      final dl = await t.downloadFile();
      await dl.writeAsBytes([0x4d, 0x5a, 1, 2]);
      await t.prepare(dl, _m('1.2.0'));
      final dir = p.join(tmp.path, 'updates');
      await File(p.join(dir, 'hon-setup-1.1.0.exe')).writeAsString('MZ');
      await File(p.join(dir, 'hon-setup-0.9.0.exe')).writeAsString('MZ');
      expect(await t.tidy('1.0.0'), '1.2.0');
      expect((await Directory(dir).list().toList()).map((e) => p.basename(e.path)), ['hon-setup-1.2.0.exe']);
      expect(await t.install(restart: false), isNull);
      expect(got!.take(6), ['setup', p.join(tmp.path, 'app', 'hon.exe'), p.join(dir, 'hon-setup-1.2.0.exe'), 'none', t.marker, 'none']);
      expect(await t.tidy('1.2.0'), isNull);
      expect(await Directory(dir).list().isEmpty, isTrue);
    });

    test('refuses a download that is not a program', () async {
      final t = WindowsSetupTarget('hon.exe', tmp.path);
      final dl = await t.downloadFile();
      await dl.writeAsString('<html>');
      await expectLater(t.prepare(dl, _m('1.2.0')), throwsA(isA<UpdateException>()));
      expect(await dl.exists(), isFalse);
    });
  });

  test('portable data folder: only builds that update themselves, and not installed ones', () async {
    final tmp = await Directory.systemTemp.createTemp('port');
    addTearDown(() => tmp.delete(recursive: true));
    final exe = p.join(tmp.path, 'hon.exe');
    expect(App.portableDir(exe, windows: true, built: true), p.join(tmp.path, portableData));
    expect(App.portableDir(exe, windows: true, built: false), isNull);
    expect(App.portableDir(exe, windows: false, built: true), isNull);
    await File(p.join(tmp.path, 'unins000.exe')).writeAsString('');
    expect(App.portableDir(exe, windows: true, built: true), isNull);
  });

  test('Windows arguments are quoted the way CommandLineToArgvW reads them', () {
    expect(quoteWindowsArg('plain'), 'plain');
    expect(quoteWindowsArg(''), '""');
    expect(quoteWindowsArg(r'C:\Program Files\Hon'), r'"C:\Program Files\Hon"');
    expect(quoteWindowsArg('C:\\a b\\'), '"C:\\a b\\\\"');
    expect(quoteWindowsArg('say "hi"'), r'"say \"hi\""');
  });

  group('Windows helper', () {
    late Directory tmp;
    late String bundle;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('winhelper');
      bundle = p.join(tmp.path, 'apps', 'Hon');
      await _windowsBundle(bundle, '1.0.0');
    });
    // The helper and what it started may still be exiting, and Windows won't
    // delete files that are open or running.
    tearDown(() async {
      for (var i = 0;; i++) {
        try {
          return await tmp.delete(recursive: true);
        } on FileSystemException {
          if (i == 50) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    });

    Future<void> run(String script, List<String> args) async {
      await File(script).writeAsString(windowsHelperScript);
      final r = await Process.run('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', script, ...args]);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    }

    test('swaps the folder, carries the data folder and keeps the old one', () async {
      await Directory(p.join(bundle, portableData, 'Library')).create(recursive: true);
      await File(p.join(bundle, portableData, 'settings.json')).writeAsString('{"mine":1}');
      final t = WindowsZipTarget(p.join(bundle, 'hon.exe'), keep: () => [], spawn: run);
      final dl = await t.downloadFile();
      await (await _windowsZip(tmp, '1.1.0', extra: {'Hon/$portableData/settings.json': '{}'})).copy(dl.path);
      await t.prepare(dl, _m('1.1.0'));
      expect(await t.install(restart: false), isNull);
      expect(await File(p.join(bundle, 'data', 'flutter_assets', 'pubspec.yaml')).readAsString(), contains('1.1.0'));
      expect(await File(p.join(bundle, portableData, 'settings.json')).readAsString(), '{"mine":1}');
      expect(await Directory(p.join(bundle, portableData, 'Library')).exists(), isTrue);
      expect(await File(p.join(t.previous, 'data', 'flutter_assets', 'pubspec.yaml')).readAsString(), contains('1.0.0'));
      expect(await Directory(t.staged).exists(), isFalse);
    });

    test('waits for the running program, then starts the new one when asked', () async {
      final sys = p.join(Platform.environment['SystemRoot'] ?? r'C:\Windows', 'System32');
      await File(p.join(sys, 'PING.EXE')).copy(p.join(bundle, 'hon.exe'));
      final t = WindowsZipTarget(p.join(bundle, 'hon.exe'), keep: () => [], spawn: run);
      final dl = await t.downloadFile();
      await (await _windowsZip(tmp, '1.1.0', program: await File(p.join(sys, 'whoami.exe')).readAsBytes())).copy(dl.path);
      await t.prepare(dl, _m('1.1.0'));
      final running = await Process.start(p.join(bundle, 'hon.exe'), ['-n', '3', '127.0.0.1']);
      final clock = Stopwatch()..start();
      await File(t.marker).writeAsString('');
      await run(t.side('update.ps1'), ['swap', t.exe, t.staged, t.previous, t.marker, portableData, 'HonTest']);
      expect(clock.elapsed, greaterThan(const Duration(milliseconds: 1500)));
      expect(await running.exitCode, 0);
      expect(await File(t.marker).exists(), isFalse);
      expect(await File(p.join(bundle, 'data', 'flutter_assets', 'pubspec.yaml')).readAsString(), contains('1.1.0'));
    });

    test('started the way the app starts it, it runs hidden and swaps the folder', () async {
      final t = WindowsZipTarget(p.join(bundle, 'hon.exe'), keep: () => []);
      final dl = await t.downloadFile();
      await (await _windowsZip(tmp, '1.1.0')).copy(dl.path);
      await t.prepare(dl, _m('1.1.0'));
      expect(await t.install(restart: false), isNull);
      final version = File(p.join(bundle, 'data', 'flutter_assets', 'pubspec.yaml'));
      for (var i = 0; i < 300 && !(await version.exists() && (await version.readAsString()).contains('1.1.0')); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final log = File('${t.side('update.ps1')}.log');
      expect(await version.readAsString(), contains('1.1.0'), reason: await log.exists() ? await log.readAsString() : 'no log');
    });

    test('runs the installer silently, then removes it', () async {
      final ran = p.join(tmp.path, 'ran.txt');
      final setup = p.join(tmp.path, 'hon-setup-1.1.0.cmd');
      await File(setup).writeAsString('@echo %* > "$ran"\r\n');
      await run(p.join(tmp.path, 'update.ps1'), ['setup', p.join(bundle, 'hon.exe'), setup, 'none', p.join(tmp.path, 'restart'), 'none', 'HonTest']);
      expect(await File(ran).readAsString(), contains('/VERYSILENT'));
      expect(await File(setup).exists(), isFalse);
    });
  }, skip: !Platform.isWindows);

  group('AppImage', () {
    late Directory tmp;
    late String image;
    final appImage = [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0, 0x41, 0x49, 2, ...List.filled(64, 0)];
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('appimage');
      image = p.join(tmp.path, 'Hon.AppImage');
      await File(image).writeAsBytes([...appImage, 1]);
    });
    tearDown(() => tmp.delete(recursive: true));

    test('replaces the file at once and keeps the old one', () async {
      final t = AppImageTarget(image);
      expect(await t.blocked(), isNull);
      final dl = await t.downloadFile();
      await dl.writeAsBytes([...appImage, 2]);
      await t.prepare(dl, _m('1.1.0'));
      expect((await File(t.staged).stat()).mode & 0x40, isNot(0));
      expect(await t.install(restart: false), isNull);
      expect((await File(image).readAsBytes()).last, 2);
      expect((await File(t.previous).readAsBytes()).last, 1);
      expect(await File(t.staged).exists(), isFalse);
      expect(await t.install(restart: false), isNotNull, reason: 'nothing prepared any more');
    });

    test('refuses a file that is not an AppImage', () async {
      final t = AppImageTarget(image);
      final dl = await t.downloadFile();
      await dl.writeAsBytes([0x7f, 0x45, 0x4c, 0x46, ...List.filled(20, 0)]);
      await expectLater(t.prepare(dl, _m('1.1.0')), throwsA(isA<UpdateException>()));
      expect(await dl.exists(), isFalse);
      expect((await File(image).readAsBytes()).last, 1);
    });
  }, skip: !Platform.isLinux);
}

Uint8List hexBytes(String hex) =>
    Uint8List.fromList([for (var i = 0; i + 1 < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);

