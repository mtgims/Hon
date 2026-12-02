// Update description for a release. Run from the repo root (build_release.sh does):
//
//   dart run tool/update_manifest.dart write <dir> <version>
//       writes <dir>/update.json: the version, its user-facing changes from
//       CHANGELOG.md, and the size and SHA-256 of every hon-* file in <dir>
//   dart run tool/update_manifest.dart verify <dir> <version>
//       checks <dir>/update.json.sig against the keys the app trusts, and every
//       listed file against its size and hash, with the app's own code
//
// The signature itself is made with OpenSSL by build_release.sh, from
// ~/.config/hon/update-key.pem.
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:hon/core/changelog.dart';
import 'package:hon/core/update_manifest.dart';

const _usage = 'Usage: dart run tool/update_manifest.dart write|verify <dir> <version>';

Future<void> main(List<String> args) async {
  if (args.length != 3) _fail(_usage);
  final dir = Directory(args[1]), version = args[2];
  final json = File('${dir.path}/update.json');
  switch (args[0]) {
    case 'write':
      final log = Changelog.parse(File('CHANGELOG.md').readAsStringSync());
      final r = log[version];
      if (r == null) _fail('No $version in CHANGELOG.md');
      final files = [
        for (final f in dir.listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path)))
          if (_name(f).startsWith('hon-'))
            {'name': _name(f), 'size': f.lengthSync(), 'sha256': '${await sha256.bind(f.openRead()).first}'}
      ];
      if (files.isEmpty) _fail('No hon-* files in ${dir.path}');
      final users = r.forUsers();
      json.writeAsStringSync('${const JsonEncoder.withIndent('  ').convert({
            'app': 'hon',
            'version': version,
            if (r.date != null) 'date': r.date!.toIso8601String().substring(0, 10),
            'changes': [
              for (final g in users.groups)
                if (g.items.isNotEmpty) {'kind': g.kind, 'items': g.items}
            ],
            'files': files,
          })}\n');
      stdout.writeln('Wrote ${json.path} (${files.length} files).');

    case 'verify':
      final sig = File('${dir.path}/update.json.sig');
      if (!json.existsSync() || !sig.existsSync()) _fail('update.json or update.json.sig is missing in ${dir.path}');
      final UpdateManifest m;
      try {
        m = UpdateManifest.verify(json.readAsBytesSync(), sig.readAsStringSync(), trustedUpdateKeys);
      } on UpdateException catch (e) {
        _fail('$e (is update-key.pem the key whose public half is in trustedUpdateKeys?)');
      }
      if (m.version != version) _fail('update.json says ${m.version}, not $version');
      for (final f in m.files.values) {
        final file = File('${dir.path}/${f.name}');
        if (!file.existsSync()) _fail('${f.name} is listed but missing');
        if (file.lengthSync() != f.size || '${await sha256.bind(file.openRead()).first}' != f.sha256) {
          _fail('${f.name} does not match update.json');
        }
      }
      for (final name in [
        for (final abi in [Abi.androidArm64, Abi.androidArm, Abi.androidX64]) ReleaseFiles.android(abi)!,
        ReleaseFiles.linuxTar, ReleaseFiles.appImage, ReleaseFiles.windowsZip, ReleaseFiles.windowsSetup, ReleaseFiles.ios,
      ]) {
        if (!m.files.containsKey(name)) stderr.writeln('Note: no $name in this release; those copies will not find an update.');
      }
      stdout.writeln('update.json for ${m.version} is signed with a trusted key and matches its ${m.files.length} files.');

    default:
      _fail(_usage);
  }
}

String _name(File f) => f.uri.pathSegments.last;

Never _fail(String m) {
  stderr.writeln(m);
  exit(1);
}
