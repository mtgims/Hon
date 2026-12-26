import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:extension_engine/src/ed25519.dart';

const usage = '''
Builds, signs and checks extension repos.

  dart run extension_engine:repo keygen <key file>
      Makes a signing key. Keep it private and backed up: losing it means users must
      re-add your repo. An OpenSSL Ed25519 key (openssl genpkey -algorithm ed25519) works too.

  dart run extension_engine:repo pack <folder> [--out <file.honx>]
      Packs an extension that brings files of its own: <folder> holds extension.js, an
      optional icon.png (or .jpg, .webp) and files/. Writes <folder>.honx unless told where.
      The same files always give the same bytes.

  dart run extension_engine:repo build <folder> [--key <key file>] [--name <repo name>]
      Writes <folder>/index.json for every .js and .honx extension under <folder>, and signs
      it into index.json.sig when given a key. Upload the folder as it is. Keep the folders
      you pack from outside it, or their extension.js is listed too.
      Themes: <folder>/themes/<id>.js sets `theme`, and <folder>/themes/<id>.sites.json lists
      its sites' configs (id, name, version, site, languages, the theme's fields; "file" names
      the file written for apps without themes, the id otherwise).

  dart run extension_engine:repo check <repo link or folder> [--pin <public key>]
      Downloads and checks a repo the way the app does.
''';

Future<void> main(List<String> args) async {
  try {
    exitCode = await run(args);
  } on RepoException catch (e) {
    stderr.writeln(e.message);
    exitCode = 1;
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    exitCode = 1;
  }
  // readManifest's isolates are gone by now; don't wait on stray handles.
  exit(exitCode);
}

Future<int> run(List<String> args) async {
  String? option(String name) {
    final i = args.indexOf(name);
    if (i < 0) return null;
    if (i + 1 >= args.length) throw FormatException('$name needs a value');
    final v = args[i + 1];
    args = [...args.take(i), ...args.skip(i + 2)];
    return v;
  }

  if (args.isEmpty) {
    stdout.write(usage);
    return 64;
  }
  final command = args.first;
  args = args.skip(1).toList();
  switch (command) {
    case 'keygen':
      if (args.length != 1) break;
      final f = File(args.single);
      if (f.existsSync()) throw FormatException('${f.path} already exists');
      final seed = List<int>.generate(32, (_) => _random.nextInt(256));
      f.writeAsStringSync('${base64.encode(seed)}\n');
      if (!Platform.isWindows) await Process.run('chmod', ['600', f.path]);
      final pub = base64.encode(ed25519PublicKey(seed));
      stdout.writeln('Private key: ${f.path}\nPublic key: $pub\nFingerprint: ${keyFingerprint(pub)}');
      return 0;
    case 'pack':
      final out = option('--out');
      if (args.length != 1) break;
      return pack(Directory(args.single), out);
    case 'build':
      final keyFile = option('--key'), name = option('--name');
      if (args.length != 1) break;
      return build(Directory(args.single), keyFile == null ? null : readKey(File(keyFile)), name);
    case 'check':
      final pin = option('--pin');
      if (args.length != 1) break;
      return check(args.single, pin);
  }
  stderr.write(usage);
  return 64;
}

final _random = Random.secure();

/// From keygen (base64 of the 32-byte seed), or an OpenSSL PEM (PKCS #8) Ed25519 key.
List<int> readKey(File f) {
  final text = f.readAsStringSync().trim();
  if (text.startsWith('-----')) {
    final der = base64.decode(text.split('\n').where((l) => !l.startsWith('-----')).join());
    const prefix = [0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20];
    if (der.length != 48 || !List.generate(16, (i) => der[i] == prefix[i]).every((x) => x)) {
      throw FormatException('${f.path} is not an Ed25519 private key');
    }
    return der.sublist(16);
  }
  final seed = base64.decode(text);
  if (seed.length != 32) throw FormatException('${f.path} is not a key made by keygen');
  return seed;
}

Future<int> pack(Directory dir, String? out) async {
  if (!dir.existsSync()) throw FormatException('No folder ${dir.path}');
  final package = ExtensionPackage.fromDirectory(dir);
  final Map<String, Object?> m;
  try {
    m = await package.readManifest();
  } on ExtensionException catch (e) {
    throw FormatException('${dir.path}: ${e.message}');
  }
  final file = File(out ?? '${dir.absolute.path.replaceFirst(RegExp(r'[/\\]+$'), '')}.honx');
  final bytes = package.encode();
  file.writeAsBytesSync(bytes);
  stdout.writeln('${m['id']} ${m['version']}: ${file.path} (${package.files.length} file${package.files.length == 1 ? '' : 's'}, ${(bytes.length / 1024).toStringAsFixed(1)} KB)');
  return 0;
}

Future<int> build(Directory dir, List<int>? seed, String? name) async {
  final root = dir.absolute.uri;
  final themeDir = Directory.fromUri(root.resolve('themes/'));
  final themes = <Map<String, Object?>>[];
  final configs = <String, (String, Map<String, Object?>)>{};
  final themeFiles = themeDir.existsSync()
      ? (themeDir.listSync().whereType<File>().where((f) => f.path.endsWith('.js')).toList()..sort((a, b) => a.path.compareTo(b.path)))
      : <File>[];
  for (final f in themeFiles) {
    final code = f.readAsStringSync();
    final Map<String, Object?> t;
    try {
      t = await Extension.readThemeManifest(code);
    } on ExtensionException catch (e) {
      throw FormatException('${f.path}: ${e.message}');
    }
    final bytes = utf8.encode(code);
    themes.add({
      'id': t['id'],
      'name': t['name'],
      'version': t['version'],
      if (t['description'] != null) 'description': t['description'],
      if (t['fields'] != null) 'fields': t['fields'],
      'url': f.absolute.uri.path.substring(root.path.length),
      'sha256': sha256.convert(bytes).toString(),
    });
    stdout.writeln('theme ${t['id']} ${t['version']}');
    final list = File(f.path.replaceFirst(RegExp(r'\.js$'), '.sites.json'));
    if (!list.existsSync()) continue;
    for (final raw in jsonDecode(list.readAsStringSync()) as List) {
      final c = (raw as Map).cast<String, Object?>();
      final file = '${c.remove('file') ?? c['id']}';
      if (!RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(file)) throw FormatException('${list.path}: bad file name $file');
      try {
        await Extension.readThemedManifest(code, c);
      } on ExtensionException catch (e) {
        throw FormatException('${list.path}: ${c['id']}: ${e.message}');
      }
      File.fromUri(root.resolve('$file.js')).writeAsStringSync(Extension.themedCode(code, c));
      configs['${c['id']}'] = ('${t['id']}', c);
    }
  }
  final files = dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => (f.path.endsWith('.js') || f.path.endsWith('.honx')) && !f.absolute.uri.path.startsWith(themeDir.uri.path))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  if (files.isEmpty) throw FormatException('No .js or .honx files in ${dir.path}');
  final entries = <Map<String, Object?>>[];
  final ids = <String>{};
  for (final f in files) {
    final bytes = f.readAsBytesSync();
    final Map<String, Object?> m;
    try {
      m = await ExtensionPackage.fromBytes(bytes).readManifest();
    } on ExtensionException catch (e) {
      throw FormatException('${f.path}: ${e.message}');
    }
    if (!ids.add(m['id'] as String)) throw FormatException('${f.path}: another file already has the id ${m['id']}');
    entries.add({
      'id': m['id'],
      'name': m['name'],
      'version': m['version'],
      if (m['description'] != null) 'description': m['description'],
      // So apps can offer a repo's extensions by language before installing any.
      if (m['languages'] case final List l when l.isNotEmpty) 'languages': l,
      // For listing the repo before anything is installed.
      if (m['adult'] == true) 'adult': true,
      if (m['icon'] is String) 'icon': m['icon'],
      'url': f.absolute.uri.path.substring(root.path.length),
      'sha256': sha256.convert(bytes).toString(),
      // The entry carries the icon already; apps give it back to the config.
      if (configs[m['id']] case (final theme, final config))
        ...{'theme': theme, 'config': {...config}..removeWhere((k, v) => k == 'icon' && v == m['icon'])},
    });
    stdout.writeln('${m['id']} ${m['version']}');
  }
  final pub = seed == null ? null : base64.encode(ed25519PublicKey(seed));
  final index = utf8.encode('${const JsonEncoder.withIndent('  ').convert({
        'name': name ?? 'Extensions',
        if (pub != null) 'keys': [pub],
        if (themes.isNotEmpty) 'themes': themes,
        'extensions': entries,
      })}\n');
  File.fromUri(root.resolve('index.json')).writeAsBytesSync(index);
  final sigFile = File.fromUri(root.resolve('index.json.sig'));
  if (seed != null) {
    sigFile.writeAsStringSync('${base64.encode(ed25519Sign(seed, index))}\n');
    stdout.writeln('Signed by $pub (${keyFingerprint(pub!)})');
  } else {
    if (sigFile.existsSync()) sigFile.deleteSync();
    stdout.writeln('Not signed: users will be warned that anyone who controls the host can change the code');
  }
  return 0;
}

Future<int> check(String where, String? pin) async {
  final local = Directory(where);
  final url = local.existsSync() ? local.absolute.uri.toString() : where;
  final client = RepoClient();
  final repo = await client.fetch(url, pinned: pin == null ? null : [pin]);
  stdout.writeln('${repo.name}: ${repo.extensions.length} extensions, '
      '${repo.signed ? 'signed by ${repo.keys.map(keyFingerprint).join(', ')}' : 'not signed'}');
  var bad = 0;
  for (final t in repo.themes) {
    try {
      await client.downloadTheme(t);
      stdout.writeln('  ok  theme ${t.id} ${t.version}');
    } on RepoException catch (x) {
      bad++;
      stdout.writeln('  bad theme ${t.id}: ${x.message}');
    }
  }
  for (final e in repo.extensions) {
    try {
      await client.download(e);
      stdout.writeln('  ok  ${e.id} ${e.version}');
    } on RepoException catch (x) {
      bad++;
      stdout.writeln('  bad ${e.id}: ${x.message}');
    }
  }
  return bad == 0 ? 0 : 1;
}
