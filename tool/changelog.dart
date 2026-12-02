// Changelog helper. Run from the repo root:
//
//   dart run tool/changelog.dart check             find mistakes in CHANGELOG.md
//   dart run tool/changelog.dart release 1.2.0     release what is under Unreleased
//   dart run tool/changelog.dart notes [1.2.0]     print a release's notes (default:
//                                                  the pubspec version; "unreleased"
//                                                  for what is waiting)
//
// "release" moves the Unreleased entries under "## [1.2.0] - <today>" and sets
// pubspec.yaml to 1.2.0 with the next build number. Review, then commit both.
import 'dart:io';

import 'package:hon/core/changelog.dart';

const _usage = 'Usage: dart run tool/changelog.dart check | release <version> | notes [version|unreleased] [--internal]';

void main(List<String> args) {
  final changelog = File('CHANGELOG.md'), pubspec = File('pubspec.yaml');
  if (!changelog.existsSync() || !pubspec.existsSync()) _fail('Run this from the repo root.');
  final text = changelog.readAsStringSync();
  final log = Changelog.parse(text);
  final words = args.where((a) => !a.startsWith('--')).toList();

  switch (words.firstOrNull) {
    case 'check':
      if (log.problems.isNotEmpty) _fail('CHANGELOG.md:\n  ${log.problems.join('\n  ')}');
      final v = pubspecVersion(pubspec.readAsStringSync());
      if (log.latest != null && v != log.latest) {
        _fail('pubspec.yaml says $v but the newest release in CHANGELOG.md is ${log.latest}.');
      }
      final waiting = log.unreleased?.groups.fold(0, (n, g) => n + g.items.length) ?? 0;
      stdout.writeln('CHANGELOG.md is fine. Last release: ${log.latest ?? 'none yet'}. Waiting to be released: $waiting.');

    case 'release':
      if (words.length != 2) _fail(_usage);
      final version = words[1];
      try {
        final next = cutRelease(text, version, DateTime.now());
        final pub = bumpPubspec(pubspec.readAsStringSync(), version);
        changelog.writeAsStringSync(next);
        pubspec.writeAsStringSync(pub);
        stdout
          ..writeln('Released $version: CHANGELOG.md and pubspec.yaml (${RegExp(r'^version: .*$', multiLine: true).firstMatch(pub)?.group(0)}) updated.')
          ..writeln('Review the diff, commit, then build with tool/build_release.sh.');
      } on FormatException catch (e) {
        _fail(e.message);
      }

    case 'notes':
      final want = words.elementAtOrNull(1) ?? pubspecVersion(pubspec.readAsStringSync());
      final r = want?.toLowerCase() == 'unreleased' ? log.unreleased : (want == null ? null : log[want]);
      if (r == null) _fail('No "$want" in CHANGELOG.md. Release it first: dart run tool/changelog.dart release $want');
      final notes = releaseNotes(r, internal: args.contains('--internal'));
      if (notes.isEmpty) _fail('$want lists no changes.');
      stdout.write(notes);

    default:
      _fail(_usage);
  }
}

Never _fail(String m) {
  stderr.writeln(m);
  exit(1);
}
