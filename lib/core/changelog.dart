/// CHANGELOG.md in keepachangelog.com format. No Flutter imports: tool/changelog.dart runs this
/// with plain `dart`.
library;

/// Display order and labels. `Internal` is ours: developer notes, hidden in the app unless
/// turned on.
const changeKinds = <String, String>{
  'Added': 'New',
  'Changed': 'Improved',
  'Removed': 'Removed',
  'Deprecated': 'Going away',
  'Security': 'Security',
  'Fixed': 'Fixed',
  'Internal': 'For developers',
};

class ChangeGroup {
  final String kind;
  final List<String> items;
  ChangeGroup(this.kind, this.items);
  bool get internal => kind == 'Internal';
}

class Release {
  /// `Unreleased` or a version like `1.2.0`.
  final String version;
  final DateTime? date;
  final List<ChangeGroup> groups;
  Release(this.version, this.date, this.groups);

  bool get unreleased => version == unreleasedName;
  bool get isEmpty => groups.every((g) => g.items.isEmpty);

  Release forUsers() => Release(version, date, [for (final g in groups) if (!g.internal) g]);
}

const unreleasedName = 'Unreleased';

final _versionRe = RegExp(r'^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$');
final _releaseRe = RegExp(r'^## \[([^\]]+)\](?: - (\d{4}-\d{2}-\d{2}))?\s*$');
final _groupRe = RegExp(r'^### (.+?)\s*$');
final _itemRe = RegExp(r'^[-*] (.*)$');
final _linkDefRe = RegExp(r'^\[[^\]]+\]: \S');

bool isVersion(String v) => _versionRe.hasMatch(v);

/// SemVer precedence: `1.2.0` < `1.10.0`, `1.2.0-beta.2` < `1.2.0-beta.10` < `1.2.0`; `+build`
/// is ignored.
int compareVersions(String a, String b) {
  (List<String>, List<String>) split(String v) {
    v = v.split('+').first;
    final dash = v.indexOf('-');
    return (
      (dash < 0 ? v : v.substring(0, dash)).split('.'),
      dash < 0 ? const [] : v.substring(dash + 1).split('.'),
    );
  }

  final (x, px) = split(a);
  final (y, py) = split(b);
  for (var i = 0; i < 3; i++) {
    final c = (int.tryParse(x.elementAtOrNull(i) ?? '') ?? 0).compareTo(int.tryParse(y.elementAtOrNull(i) ?? '') ?? 0);
    if (c != 0) return c;
  }
  if (px.isEmpty || py.isEmpty) return px.isEmpty == py.isEmpty ? 0 : (px.isEmpty ? 1 : -1);
  for (var i = 0; i < px.length && i < py.length; i++) {
    final m = int.tryParse(px[i]), n = int.tryParse(py[i]);
    final c = m != null && n != null
        ? m.compareTo(n)
        : m != null
            ? -1 // numeric identifiers sort before words
            : n != null
                ? 1
                : px[i].compareTo(py[i]);
    if (c != 0) return c;
  }
  return px.length.compareTo(py.length);
}

class Changelog {
  final List<Release> releases;
  final List<String> problems;
  Changelog(this.releases, [this.problems = const []]);

  /// Never throws; anything unreadable goes in [problems].
  factory Changelog.parse(String text) {
    final releases = <Release>[];
    final problems = <String>[];
    List<String>? item; // lines of the current bullet
    ChangeGroup? group;
    var inComment = false;

    void endItem() {
      final i = item, g = group;
      if (i != null && g != null) g.items.add(i.join(' '));
      item = null;
    }

    final lines = text.replaceAll('\r\n', '\n').split('\n');
    for (final (i, raw) in lines.indexed) {
      final n = i + 1, line = raw.trimRight();
      if (inComment) {
        // Entries added after the guide's own "### Added" would never show.
        final after = lines[i - 1].trim();
        if (_itemRe.hasMatch(line.trimLeft()) && _groupRe.hasMatch(after)) {
          problems.add('Line $n: a change inside the comment at the top is hidden; move it under ## [$unreleasedName]');
        }
        if (line.contains('-->')) inComment = false;
        continue;
      }
      if (line.trimLeft().startsWith('<!--')) {
        inComment = !line.contains('-->');
        continue;
      }
      if (line.startsWith('# ') || _linkDefRe.hasMatch(line)) continue;

      final r = _releaseRe.firstMatch(line);
      if (r != null) {
        endItem();
        group = null;
        final v = r.group(1)!, d = r.group(2);
        if (v == unreleasedName) {
          if (d != null) problems.add('Line $n: Unreleased has no date');
          releases.add(Release(v, null, []));
        } else {
          if (!isVersion(v)) problems.add('Line $n: "$v" is not a version like 1.2.0');
          final date = d == null ? null : DateTime.tryParse(d);
          if (date == null) problems.add('Line $n: $v needs a date, as "## [$v] - YYYY-MM-DD"');
          releases.add(Release(v, date, []));
        }
        continue;
      }
      if (line.startsWith('## ')) {
        problems.add('Line $n: release headings look like "## [1.2.0] - YYYY-MM-DD"');
        continue;
      }

      final g = _groupRe.firstMatch(line);
      if (g != null) {
        endItem();
        final kind = g.group(1)!;
        if (releases.isEmpty) {
          problems.add('Line $n: "### $kind" comes before any release');
          group = null;
        } else {
          if (!changeKinds.containsKey(kind)) {
            problems.add('Line $n: unknown section "$kind" (use ${changeKinds.keys.join(', ')})');
          }
          group = releases.last.groups.where((x) => x.kind == kind).firstOrNull;
          if (group != null) problems.add('Line $n: "$kind" appears twice in ${releases.last.version}');
          group ??= (releases.last.groups..add(ChangeGroup(kind, []))).last;
        }
        continue;
      }

      final it = _itemRe.firstMatch(line);
      if (it != null) {
        endItem();
        if (group == null) {
          if (releases.isNotEmpty) problems.add('Line $n: change outside a "### Added"-style section');
        } else {
          item = [it.group(1)!.trim()];
        }
        continue;
      }
      if (line.trim().isEmpty) {
        endItem();
        continue;
      }
      if (item != null && raw.startsWith(RegExp(r'\s'))) {
        item!.add(line.trim()); // continuation of a long bullet
      } else if (releases.isNotEmpty) {
        problems.add('Line $n: write changes as "- " bullets');
      }
    }
    endItem();

    final unreleased = releases.where((r) => r.unreleased).length;
    if (unreleased == 0) problems.add('Missing "## [$unreleasedName]" at the top');
    if (unreleased > 1) problems.add('More than one "## [$unreleasedName]"');
    if (releases.isNotEmpty && unreleased == 1 && !releases.first.unreleased) {
      problems.add('"## [$unreleasedName]" must come first');
    }
    final dated = [for (final r in releases) if (!r.unreleased && isVersion(r.version)) r];
    final seen = <String>{};
    for (final (i, r) in dated.indexed) {
      if (!seen.add(r.version)) problems.add('${r.version} appears twice');
      if (i > 0) {
        final prev = dated[i - 1];
        if (compareVersions(prev.version, r.version) <= 0) {
          problems.add('${prev.version} is listed above ${r.version}; newest goes first');
        }
        if (prev.date != null && r.date != null && prev.date!.isBefore(r.date!)) {
          problems.add('${prev.version} is dated before ${r.version}');
        }
      }
      if (r.isEmpty) problems.add('${r.version} lists no changes');
    }
    return Changelog(releases, problems);
  }

  Release? get unreleased => releases.where((r) => r.unreleased).firstOrNull;
  List<Release> get published => [for (final r in releases) if (!r.unreleased) r];
  String? get latest => published.firstOrNull?.version;

  Release? operator [](String version) => releases.where((r) => r.version == version).firstOrNull;

  /// After [after] (exclusive) up to [upTo] (inclusive), newest first.
  List<Release> between(String after, String upTo) => [
        for (final r in published)
          if (isVersion(r.version) && compareVersions(r.version, after) > 0 && compareVersions(r.version, upTo) <= 0) r
      ];
}

/// Markdown, for a release page or store listing.
String releaseNotes(Release r, {bool internal = false}) {
  final b = StringBuffer();
  for (final g in r.groups) {
    if (g.items.isEmpty || (g.internal && !internal)) continue;
    if (b.isNotEmpty) b.writeln();
    b.writeln('### ${changeKinds[g.kind] ?? g.kind}');
    for (final i in g.items) {
      b.writeln('- $i');
    }
  }
  return b.toString();
}

/// Moves the Unreleased entries under a new `## [version] - date` heading and leaves an empty
/// Unreleased block above. With [repo] (`https://github.com/owner/name`) it also writes the
/// comparison links at the bottom, for tags named `v1.2.0`. Throws [FormatException] if the
/// file has problems, nothing is unreleased, or [version] isn't newer than the last release.
String cutRelease(String text, String version, DateTime date, {String? repo}) {
  final log = Changelog.parse(text);
  if (log.problems.isNotEmpty) throw FormatException('Fix CHANGELOG.md first:\n${log.problems.join('\n')}');
  if (!isVersion(version)) throw FormatException('"$version" is not a version like 1.2.0');
  if (log.unreleased == null || log.unreleased!.isEmpty) {
    throw const FormatException('Nothing under "## [Unreleased]" to release');
  }
  final last = log.latest;
  if (last != null && compareVersions(version, last) <= 0) {
    throw FormatException('$version is not newer than the last release, $last');
  }
  final day = '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  final nl = text.contains('\r\n') ? '\r\n' : '\n';
  final heading = RegExp(r'^## \[Unreleased\][ \t]*$', multiLine: true);
  var out = text.replaceFirst(heading, '## [$unreleasedName]$nl$nl## [$version] - $day');
  if (repo == null) return out;

  repo = repo.replaceFirst(RegExp(r'/+$'), '');
  final links = [
    '[$unreleasedName]: $repo/compare/v$version...HEAD',
    last == null ? '[$version]: $repo/releases/tag/v$version' : '[$version]: $repo/compare/v$last...v$version',
  ].join(nl);
  out = out.replaceFirst(RegExp(r'^\[Unreleased\]: .*(\r?\n|$)', multiLine: true), '');
  final first = RegExp(r'^\[[^\]]+\]: \S', multiLine: true).firstMatch(out);
  if (first != null) return out.replaceRange(first.start, first.start, '$links$nl');
  return '${out.trimRight()}$nl$nl$links$nl';
}

/// Sets `version: x.y.z+n` with the build number raised by one (Android needs it to grow).
String bumpPubspec(String pubspec, String version) {
  final re = RegExp(r'^version:[ \t]*([^\s+]+)(?:\+(\d+))?[ \t]*$', multiLine: true);
  final m = re.firstMatch(pubspec);
  if (m == null) throw const FormatException('No "version:" line in pubspec.yaml');
  final build = (int.tryParse(m.group(2) ?? '') ?? 0) + 1;
  return pubspec.replaceRange(m.start, m.end, 'version: $version+$build');
}

/// Without the build number.
String? pubspecVersion(String pubspec) =>
    RegExp(r'^version:[ \t]*([^\s+]+)', multiLine: true).firstMatch(pubspec)?.group(1);
