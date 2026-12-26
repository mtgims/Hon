import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/changelog.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/about_screen.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hon/ui/navigation.dart';

const sample = '''# Changelog

Intro text for readers.

<!--
Guide for writers, ignored.
### Bogus
-->

## [Unreleased]

### Fixed
- Pending fix.

## [1.1.0] - 2026-12-20

### Added
- Pick a **reading mode** per gallery in
  Settings › Reader.
- New `info.json` field.

### Internal
- Moved code around.

## [1.0.0] - 2026-12-01

### Added
- First release.

[1.1.0]: https://example.org/compare/v1.0.0...v1.1.0
''';

void main() {
  group('parse', () {
    test('reads releases, groups, long bullets; skips comments and link lines', () {
      final log = Changelog.parse(sample);
      expect(log.problems, isEmpty);
      expect([for (final r in log.releases) r.version], ['Unreleased', '1.1.0', '1.0.0']);
      expect(log.latest, '1.1.0');
      final r = log['1.1.0']!;
      expect(r.date, DateTime(2026, 12, 20));
      expect([for (final g in r.groups) g.kind], ['Added', 'Internal']);
      expect(r.groups.first.items, ['Pick a **reading mode** per gallery in Settings › Reader.', 'New `info.json` field.']);
      expect(r.forUsers().groups.map((g) => g.kind), ['Added']);
    });

    test('lists every mistake with its line', () {
      final log = Changelog.parse('''
## [1.0.0] - 2026-12-01
### Added
- One.
## [Unreleased]
### Improved
- Two.
## [1.1.0]
- Loose bullet.
Some paragraph.
## [0.9] - 2026-11-01
## Notes
''');
      final all = log.problems.join('\n');
      expect(all, contains('must come first'));
      expect(all, contains('unknown section "Improved"'));
      expect(all, contains('1.1.0 needs a date'));
      expect(all, contains('change outside'));
      expect(all, contains('write changes as "- " bullets'));
      expect(all, contains('"0.9" is not a version'));
      expect(all, contains('release headings look like'));
    });

    test('order, dates and duplicates', () {
      String log(String body) => Changelog.parse('## [Unreleased]\n$body').problems.join('\n');
      const one = '### Added\n- x\n';
      expect(log('## [1.0.0] - 2026-01-01\n$one## [1.1.0] - 2026-02-01\n$one'), contains('newest goes first'));
      expect(log('## [1.1.0] - 2026-01-01\n$one## [1.0.0] - 2026-02-01\n$one'), contains('dated before'));
      expect(log('## [1.0.0] - 2026-01-01\n$one## [1.0.0] - 2026-01-01\n$one'), contains('appears twice'));
      expect(log('## [1.0.0] - 2026-01-01\n'), contains('lists no changes'));
      expect(Changelog.parse('## [1.0.0] - 2026-01-01\n$one').problems.join(), contains('Missing'));
    });

    test('a change pasted into the guide comment is flagged', () {
      String log(String guide) => Changelog.parse('<!--\n$guide\n-->\n## [Unreleased]\n### Added\n- x\n').problems.join('\n');
      expect(log('    ### Added       something new\n    ### Fixed       a bug is gone\n\n- One line per change.'), isEmpty);
      expect(log('    ### Added       something new\n- Something new.'), contains('inside the comment'));
      expect(log('    ### Added       something new\n    - Something new.'), contains('inside the comment'));
    });

    test('never throws on garbage', () {
      expect(Changelog.parse('').problems, isNotEmpty);
      expect(() => Changelog.parse('### Added\n- \n## [\n\u0000'), returnsNormally);
    });
  });

  test('versions compare like semver', () {
    expect(compareVersions('1.10.0', '1.9.0'), greaterThan(0));
    expect(compareVersions('1.0.0-beta.1', '1.0.0'), lessThan(0));
    expect(compareVersions('1.0.0-beta.2', '1.0.0-beta.10'), lessThan(0));
    expect(compareVersions('1.0.0-alpha', '1.0.0-alpha.1'), lessThan(0));
    expect(compareVersions('1.0.0-1', '1.0.0-alpha'), lessThan(0));
    expect(compareVersions('2.0.0', '2.0.0'), 0);
    expect(isVersion('1.2.3'), isTrue);
    expect(isVersion('1.2'), isFalse);
  });

  test('between gives what changed for an update', () {
    final log = Changelog.parse(sample);
    expect(log.between('1.0.0', '1.1.0').map((r) => r.version), ['1.1.0']);
    expect(log.between('0.1.0', '1.1.0').map((r) => r.version), ['1.1.0', '1.0.0']);
    expect(log.between('1.1.0', '1.1.0'), isEmpty);
  });

  test('release notes use user words and hide developer notes', () {
    final r = Changelog.parse(sample)['1.1.0']!;
    expect(releaseNotes(r), startsWith('### New\n- Pick'));
    expect(releaseNotes(r), isNot(contains('Moved code')));
    expect(releaseNotes(r, internal: true), contains('### For developers\n- Moved code around.'));
  });

  group('cutting a release', () {
    test('moves Unreleased under the new version and keeps an empty Unreleased', () {
      final out = cutRelease(sample, '1.2.0', DateTime(2026, 12, 24));
      final log = Changelog.parse(out);
      expect(log.problems, isEmpty);
      expect(log.unreleased!.isEmpty, isTrue);
      expect(log.latest, '1.2.0');
      expect(log['1.2.0']!.groups.single.items, ['Pending fix.']);
      expect(log['1.2.0']!.date, DateTime(2026, 12, 24));
      expect(out, contains('<!--\nGuide for writers'));
    });

    test('writes comparison links for v-tags, newest first', () {
      const repo = 'https://github.com/o/r';
      final out = cutRelease(sample, '1.2.0', DateTime(2026, 12, 24), repo: '$repo/');
      expect(out, endsWith('[Unreleased]: $repo/compare/v1.2.0...HEAD\n[1.2.0]: $repo/compare/v1.1.0...v1.2.0\n'
          '[1.1.0]: https://example.org/compare/v1.0.0...v1.1.0\n'));
      expect(Changelog.parse(out).problems, isEmpty);

      final next = cutRelease(out.replaceFirst('## [Unreleased]\n', '## [Unreleased]\n\n### Fixed\n- More.\n'), '1.2.1',
          DateTime(2026, 12, 25), repo: repo);
      expect('[Unreleased]:'.allMatches(next), hasLength(1));
      expect(next, contains('[Unreleased]: $repo/compare/v1.2.1...HEAD\n[1.2.1]: $repo/compare/v1.2.0...v1.2.1\n[1.2.0]:'));

      const first = '# Changelog\n\n## [Unreleased]\n\n### Added\n- Everything.\n';
      expect(cutRelease(first, '1.0.0', DateTime(2026, 12, 24), repo: repo),
          endsWith('- Everything.\n\n[Unreleased]: $repo/compare/v1.0.0...HEAD\n[1.0.0]: $repo/releases/tag/v1.0.0\n'));
    });

    test('refuses an empty Unreleased, an older version or a broken file', () {
      final released = cutRelease(sample, '1.2.0', DateTime(2026, 12, 24));
      expect(() => cutRelease(released, '1.3.0', DateTime(2026, 12, 25)), throwsFormatException);
      expect(() => cutRelease(sample, '1.1.0', DateTime(2026, 12, 24)), throwsFormatException);
      expect(() => cutRelease(sample, 'next', DateTime(2026, 12, 24)), throwsFormatException);
      expect(() => cutRelease('$sample\n### Bogus\n', '1.2.0', DateTime(2026, 12, 24)), throwsFormatException);
    });

    test('pubspec gets the version and the next build number', () {
      expect(bumpPubspec('name: x\nversion: 1.0.0+7\n', '1.1.0'), 'name: x\nversion: 1.1.0+8\n');
      expect(bumpPubspec('version: 1.0.0\n', '1.0.1'), 'version: 1.0.1+1\n');
      expect(pubspecVersion('version: 1.2.3+4\n'), '1.2.3');
      expect(() => bumpPubspec('name: x\n', '1.0.0'), throwsFormatException);
    });
  });

  test('CHANGELOG.md is valid and in step with pubspec.yaml', () {
    final log = Changelog.parse(File('CHANGELOG.md').readAsStringSync());
    expect(log.problems, isEmpty, reason: log.problems.join('\n'));
    final v = pubspecVersion(File('pubspec.yaml').readAsStringSync());
    if (log.latest != null) expect(v, log.latest, reason: 'run: dart run tool/changelog.dart release <version>');
    final pub = File('pubspec.yaml').readAsStringSync();
    expect(pub, contains('    - CHANGELOG.md'));
    expect(pub, contains('    - pubspec.yaml'));
  });

  test('changes are short and in everyday words', () {
    final log = Changelog.parse(File('CHANGELOG.md').readAsStringSync());
    final jargon = RegExp(r'`|\b(isolates?|cached?|threads?|pars(e|ed|ing)|refactor\w*|API|JSON|\w+\.dart|\d+ ms)\b');
    for (final r in log.releases) {
      for (final g in r.forUsers().groups) {
        for (final i in g.items) {
          final where = '${r.version}, ${g.kind}: $i';
          expect(i.length, lessThanOrEqualTo(260), reason: where);
          expect(jargon.firstMatch(i)?.group(0), isNull, reason: where);
          final headline = RegExp(r'^\*\*(.{3,60}?)\*\* ?').hasMatch(i);
          expect(headline, !const ['Fixed', 'Security'].contains(g.kind), reason: 'a headline or not: $where');
        }
      }
    }
  });

  group('in the app', () {
    Future<void> start(WidgetTester t, {Object? seen, bool show = true}) async {
      t.view.physicalSize = const Size(1280, 860);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      AppInfo.testValue = AppInfo('1.1.0', Changelog.parse(sample));
      addTearDown(() => AppInfo.testValue = null);
      await t.runAsync(() async {
        final d = await Directory.systemTemp.createTemp();
        addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
        app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
      });
      app.settings
        ..set('ui.layout', 'desktop')
        ..set('theme.animations', false)
        ..set('about.whatsNew', show);
      if (seen != null) app.settings.set('about.seen', seen);
      app.settings.tabs = [];
      await t.pumpWidget(const ReaderApp());
      await t.pump();
      await t.pump();
    }

    testWidgets('a change shows its headline as a title, and many fixes wait behind their count', (t) async {
      await start(t);
      Release release(int fixes) => Release('2.0.0', null, [
            ChangeGroup('Fixed', [for (var i = 1; i <= fixes; i++) 'Fix number $i.']),
            ChangeGroup('Added', ['**Bring your own comics.** Import CBZ files.']),
          ]);
      Future<void> show(int fixes) => t.pumpWidget(MaterialApp(key: ValueKey(fixes), home: Scaffold(body: SingleChildScrollView(child: ReleaseChanges(release(fixes))))));
      await show(4);
      expect(find.text('Bring your own comics'), findsOneWidget);
      expect(find.text('Import CBZ files.', findRichText: true), findsOneWidget);
      expect(find.textContaining('Fix number', findRichText: true), findsNothing);
      expect(t.getRect(find.text('New')).top, lessThan(t.getRect(find.text('4 fixes')).top));
      await t.tap(find.text('4 fixes'));
      await t.pump();
      expect(find.textContaining('Fix number', findRichText: true), findsNWidgets(4));
      await t.tap(find.text('4 fixes'));
      await t.pump();
      expect(find.textContaining('Fix number', findRichText: true), findsNothing);
      await show(3);
      expect(find.textContaining('Fix number', findRichText: true), findsNWidgets(3));
    });

    testWidgets('a fresh install records its version and shows nothing', (t) async {
      await start(t);
      expect(find.byType(WhatsNewDialog), findsNothing);
      expect(app.settings.raw('about.seen'), '1.1.0');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('after an update, only the new changes, without developer notes', (t) async {
      await start(t, seen: '1.0.0');
      expect(find.text("What's new in 1.1.0"), findsOneWidget);
      expect(find.textContaining('Pick a', findRichText: true), findsOneWidget);
      expect(find.textContaining('First release', findRichText: true), findsNothing);
      expect(find.textContaining('Moved code', findRichText: true), findsNothing);
      expect(app.settings.raw('about.seen'), '1.1.0');
      await t.tap(find.text("Don't show again"));
      await t.pump();
      expect(find.byType(WhatsNewDialog), findsNothing);
      expect(app.settings.b('about.whatsNew'), isFalse);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('turned off: no dialog, version still recorded', (t) async {
      await start(t, seen: '1.0.0', show: false);
      expect(find.byType(WhatsNewDialog), findsNothing);
      expect(app.settings.raw('about.seen'), '1.1.0');
      await t.pumpWidget(const SizedBox());
    });

    for (final width in [360.0, 1280.0]) {
      testWidgets('a row of About that opens something has its icon beside its name (${width.toInt()})', (t) async {
        await start(t);
        t.view.physicalSize = Size(width, 860);
        app.settings.set('ui.layout', width < 600 ? 'touch' : 'desktop');
        openSettings('About');
        await t.pumpAndSettle();
        for (final (name, icon) in [('Licenses', Icons.chevron_right), ('Catalogue by MangaBaka', Icons.open_in_new)]) {
          final row = find.ancestor(of: find.text(name), matching: find.byType(FieldRow)), label = t.getRect(find.text(name));
          final to = t.getRect(find.descendant(of: row, matching: find.byIcon(icon)));
          expect(to.left, greaterThan(label.right), reason: name);
          expect(to.center.dy, closeTo(t.getRect(row).center.dy, 1), reason: name);
        }
        await t.pumpWidget(const SizedBox());
      });
    }

    testWidgets('View more opens Settings › About with every release', (t) async {
      await start(t, seen: '1.0.0');
      await t.tap(find.text('View more'));
      await t.pump();
      await t.pump();
      expect(nav.settingsCategory.value, 'About');
      expect(find.text('Version 1.1.0'), findsOneWidget);
      expect(find.text('Version 1.0.0'), findsOneWidget);
      expect(find.text('Not released yet'), findsOneWidget);
      expect(find.text('Installed'), findsOneWidget);
      expect(find.textContaining('Moved code', findRichText: true), findsNothing);
      app.settings.set('about.internal', true);
      await t.pump();
      expect(find.text('For developers'), findsOneWidget);
      expect(find.textContaining('Moved code', findRichText: true), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  });
}
