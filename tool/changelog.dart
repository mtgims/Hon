// Changelog helper. Run from the repo root:
//
//   dart run tool/changelog.dart check             find mistakes in CHANGELOG.md
//   dart run tool/changelog.dart release 1.2.0     release what is under Unreleased
//   dart run tool/changelog.dart tag               tag the committed release as v1.2.0
//   dart run tool/changelog.dart notes [1.2.0]     print a release's notes (default:
//                                                  the pubspec version; "unreleased"
//                                                  for what is waiting)
//
// Follows keepachangelog.com 1.1.0 and semver.org 2.0.0 (see "Versions" in CHANGELOG.md).
// "release" moves the Unreleased entries under "## [1.2.0] - <today>", updates the comparison
// links at the bottom and sets pubspec.yaml to 1.2.0 with the next build number. Review,
// commit both, then "tag" (it only tags; pushing the tag is up to you).
import 'dart:io';

import 'package:hon/core/changelog.dart';

const _usage = 'Usage: dart run tool/changelog.dart check | release <version> | tag | notes [version|unreleased] [--internal]';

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
        final next = cutRelease(text, version, DateTime.now(), repo: _repoUrl());
        final pub = bumpPubspec(pubspec.readAsStringSync(), version);
        changelog.writeAsStringSync(next);
        pubspec.writeAsStringSync(pub);
        stdout
          ..writeln('Released $version: CHANGELOG.md and pubspec.yaml (${RegExp(r'^version: .*$', multiLine: true).firstMatch(pub)?.group(0)}) updated.')
          ..writeln('Review the diff, commit, then: dart run tool/changelog.dart tag');
      } on FormatException catch (e) {
        _fail(e.message);
      }

    case 'tag':
      final v = pubspecVersion(pubspec.readAsStringSync());
      final r = v == null ? null : log[v];
      if (r == null) _fail('pubspec.yaml says $v, which CHANGELOG.md has no release for. Run "release" first.');
      if (_git(['status', '--porcelain']).isNotEmpty) _fail('Commit the release first; the working tree has changes.');
      final tag = 'v$v';
      if (_git(['tag', '--list', tag]).isNotEmpty) _fail('$tag already exists.');
      final res = Process.runSync('git', ['tag', '-a', '--cleanup=verbatim', tag, '-m', 'Hon $v\n\n${releaseNotes(r)}']);
      if (res.exitCode != 0) _fail('git tag failed: ${res.stderr}');
      stdout.writeln('Tagged $tag. Push it with: git push origin $tag');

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

String _git(List<String> args) {
  final r = Process.runSync('git', args);
  if (r.exitCode != 0) _fail('git ${args.join(' ')} failed: ${r.stderr}');
  return (r.stdout as String).trim();
}

/// origin as https://host/owner/name, for the comparison links; null without a remote.
String? _repoUrl() {
  final r = Process.runSync('git', ['remote', 'get-url', 'origin']);
  if (r.exitCode != 0) return null;
  var url = (r.stdout as String).trim().replaceFirst(RegExp(r'\.git$'), '');
  final ssh = RegExp(r'^(?:ssh://)?git@([^:/]+)[:/](.+)$').firstMatch(url);
  if (ssh != null) url = 'https://${ssh.group(1)}/${ssh.group(2)}';
  return url.startsWith('https://') ? url : null;
}

Never _fail(String m) {
  stderr.writeln(m);
  exit(1);
}
