import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/naming.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/store.dart';
import 'package:path/path.dart' as p;

Gallery g({String source = 'site', String title = 'A Title', List<String> tags = const [], int pages = 20}) =>
    Gallery(source: source, id: '123/abcdefabcd', title: title, pages: pages, tags: tags.map(Tag.parse).toList());

void main() {
  group('blacklist', () {
    test('ships empty and hides nothing', () {
      final s = Settings();
      expect(s.rules, isEmpty);
      expect(s.tabs, isEmpty);
      for (final t in [['tag:anything'], ['female:glasses', 'male:hat'], <String>[]]) {
        expect(s.verdict(g(tags: t), 'browse').action, isNull);
      }
    });
    test('account blacklist is ignored unless the user opts in', () {
      final s = Settings();
      final x = g()..accountBlacklisted = true;
      expect(s.verdict(x, 'browse').action, isNull);
      s.set('bl.account', 'blur');
      expect(s.verdict(x, 'browse').action, BlAction.blur);
    });
    test('bare tag matches any namespace, full key only its own', () {
      final bare = BlRule(pattern: 'Glasses'), full = BlRule(pattern: 'female:glasses');
      expect(bare.matches(g(tags: ['male:glasses'])), isTrue);
      expect(full.matches(g(tags: ['male:glasses'])), isFalse);
      expect(full.matches(g(tags: ['female:glasses'])), isTrue);
      expect(bare.matches(g(tags: ['tag:sunglasses'])), isFalse);
    });
    test('wildcard, regex, contains, numeric, source scope', () {
      expect(BlRule(match: BlMatch.wildcard, pattern: '*glass*').matches(g(tags: ['tag:sunglasses'])), isTrue);
      expect(BlRule(field: BlField.title, match: BlMatch.regex, pattern: r'^A\s').matches(g()), isTrue);
      expect(BlRule(field: BlField.title, match: BlMatch.contains, pattern: 'TITLE').matches(g()), isTrue);
      expect(BlRule(field: BlField.pages, pattern: '<21').matches(g()), isTrue);
      expect(BlRule(field: BlField.pages, pattern: '<20').matches(g()), isFalse);
      expect(BlRule(pattern: 'a', sources: {'other'}).matches(g(tags: ['tag:a'])), isFalse);
    });
    test('invalid rules never match and never throw', () {
      for (final r in [
        BlRule(match: BlMatch.regex, pattern: '('),
        BlRule(pattern: ' '),
        BlRule(field: BlField.pages, pattern: 'lots'),
      ]) {
        expect(r.problem, isNotNull);
        expect(r.matches(g(tags: ['tag:(', 'tag: '])), isFalse);
      }
    });
    test('matcher follows edits', () {
      final r = BlRule(pattern: 'a');
      expect(r.matches(g(tags: ['tag:a'])), isTrue);
      r.pattern = 'b';
      expect(r.matches(g(tags: ['tag:a'])), isFalse);
    });
    test('allow beats hide beats blur; lists can be disabled', () {
      final rules = [
        BlRule(pattern: 'a', action: BlAction.blur),
        BlRule(pattern: 'a', list: 'L'),
        BlRule(pattern: 'b', action: BlAction.allow),
      ];
      expect(judge(g(tags: ['tag:a']), rules).action, BlAction.hide);
      expect(judge(g(tags: ['tag:a', 'tag:b']), rules).action, isNull);
      expect(judge(g(tags: ['tag:a']), rules, {'L'}).action, BlAction.blur);
    });
    test('text import', () {
      final r = parseBlacklistText('# c\nglasses\n!artist=foo\n~/^x+\$/\ntitle=preview\n*wip*\n');
      expect(r.map((x) => '${x.action.name}/${x.field.name}/${x.match.name}/${x.pattern}'), [
        'hide/tag/exact/glasses', 'allow/artist/exact/foo', r'blur/tag/regex/^x+$',
        'hide/title/contains/preview', 'hide/tag/wildcard/*wip*',
      ]);
    });
  });

  group('query', () {
    test('round trip', () {
      final q = SearchQuery(text: 't', include: ['a'], exclude: ['b'], sort: 'popular', feed: 'f', minPages: 2, maxPages: 9);
      expect(jsonEncode(SearchQuery.fromJson(jsonDecode(jsonEncode(q.toJson()))).toJson()), jsonEncode(q.toJson()));
      // Older exports carry fields that no longer exist.
      expect(SearchQuery.fromJson({'text': 'x', 'minRating': 4, 'hiddenCategories': ['a'], 'expunged': true}).text, 'x');
    });
    test('local search', () {
      final x = g(tags: ['artist:some one', 'tag:glasses']);
      expect(matchesLocal(x, 'title artist:"some one" -hat pages:>=20'), isTrue);
      expect(matchesLocal(x, '-glasses'), isFalse);
      expect(matchesLocal(x, ''), isTrue);
    });
  });

  group('naming', () {
    test('safe on every OS', () {
      expect(safeSegment('a/b:c*?'), 'a_b_c__');
      expect(safeSegment('..'), '_');
      expect(safeSegment('CON'), '_CON');
      expect(utf8.encode(safeSegment('あ' * 300)).length, lessThanOrEqualTo(180));
    });
    test('values cannot add path segments', () {
      expect(expandFolder('{source}/{title}', g(title: '../../x')), ['site', '.._.._x']);
      expect(expandFolder('', g()), ['site 123']);
    });
    test('long titles keep the id', () {
      final s = expandFolder('{title} [{id}]', g(title: 'あ' * 300)).single;
      expect(s, endsWith('[123]'));
      expect(utf8.encode(s).length, lessThanOrEqualTo(180));
    });
    test('page always present', () => expect(expandFile('x', g(), 4), 'x005'));
  });

  test('choosing the default value again counts as default', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    final s = Settings(JsonFile('${d.path}/s.json'));
    final width = options.firstWhere((o) => o.key == 'grid.width').def as double;
    s.set('theme.mode', 'light');
    s.set('grid.width', width + 20);
    expect(s.isDefault('theme.mode'), isFalse);
    expect(s.isDefault('grid.width'), isFalse);
    s.set('theme.mode', 'dark');
    s.set('grid.width', width.toInt()); // an int equal to the double default
    expect(s.isDefault('theme.mode'), isTrue);
    expect(s.isDefault('grid.width'), isTrue);
    s.setKeys('next', ['N']);
    s.setKeys('next', [...defaultKeys['next']!]);
    expect(s.raw('keys'), isNull);
    // Files from older versions stored defaults: they load as default.
    await File('${d.path}/old.json').writeAsString('{"theme.mode": "dark", "grid.width": $width, "reader.mode": "rtl"}');
    final old = Settings(JsonFile('${d.path}/old.json'));
    await old.load();
    expect(old.isDefault('theme.mode'), isTrue);
    expect(old.isDefault('grid.width'), isTrue);
    expect(old.s('reader.mode'), 'rtl'); // a real choice is kept
  });

  test('settings survive restart, corrupt values fall back', () async {
    final d = await Directory.systemTemp.createTemp();
    final s = Settings(JsonFile('${d.path}/s.json'));
    s.set('grid.width', 200);
    s.set('theme.mode', 'nonsense');
    s.rules = [BlRule(pattern: 'p')];
    await s.flush();
    final t = Settings(JsonFile('${d.path}/s.json'));
    await t.load();
    expect(t.d('grid.width'), 200.0);
    expect(t.s('theme.mode'), 'dark');
    expect(t.rules.single.pattern, 'p');
    await d.delete(recursive: true);
  });

  test('settings can never be removed from navigation', () {
    final s = Settings()..nav = [];
    expect(s.nav, contains('settings'));
    expect(s.nav.length, greaterThanOrEqualTo(2));
  });

  test('library: scan, cbz, hostile archive paths, delete', () async {
    final d = await Directory.systemTemp.createTemp();
    final root = Directory('${d.path}/lib');
    await Directory('${root.path}/a').create(recursive: true);
    await File('${root.path}/a/1.png').writeAsBytes([0x89, 0x50, 0x4E, 0x47]);
    await File('${root.path}/a/notes.txt').writeAsString('mine');
    await Directory('${root.path}/part').create();
    await File('${root.path}/part/1.png').writeAsBytes([1]);
    await File('${root.path}/part/.incomplete').writeAsString('x');
    final arc = Archive()
      ..add(ArchiveFile.bytes('../../evil.png', [1]))
      ..add(ArchiveFile.bytes('p10.png', [2]))
      ..add(ArchiveFile.bytes('p2.png', [3]));
    await File('${root.path}/c.cbz').writeAsBytes(ZipEncoder().encode(arc));
    final l = Library(() => root.path, '${d.path}/cache');
    await l.scan();
    expect(l.items.map((i) => i.gallery.title).toSet(), {'a', 'c'});
    final cbz = l.items.firstWhere((i) => i.isArchive);
    final pages = await l.pages(cbz);
    expect(pages.length, 3);
    expect((await pages[1].readAsBytes()).single, 3); // natural order
    expect(await File('${d.path}/evil.png').exists(), isFalse);
    await l.delete(l.items.firstWhere((i) => !i.isArchive));
    expect(await File('${root.path}/a/notes.txt').exists(), isTrue);
    await d.delete(recursive: true);
  });

  test('library: a CBZ is read from inside; copies older versions left beside it go only if identical', () async {
    final d = await Directory.systemTemp.createTemp();
    final root = Directory('${d.path}/lib')..createSync();
    List<int> zip(Gallery? g, List<int> page1) {
      final a = Archive()
        ..add(ArchiveFile.bytes('002.png', [9]))
        ..add(ArchiveFile.bytes('001.png', page1));
      if (g != null) a.add(ArchiveFile.bytes('info.json', utf8.encode(g.encode())));
      return ZipEncoder().encode(a);
    }

    final g = Gallery(source: 'x', id: '1', title: 'Inside', pages: 2);
    // An old download: identical copies beside it, which go.
    File('${root.path}/old.cbz').writeAsBytesSync(zip(g, [1, 2]));
    File('${root.path}/old.cbz.json').writeAsStringSync(g.encode());
    File('${root.path}/old.cbz.cover').writeAsBytesSync([1, 2]);
    // Copies that don't match what's inside stay.
    final h = Gallery(source: 'x', id: '2', title: 'Second', pages: 2);
    File('${root.path}/kept.cbz').writeAsBytesSync(zip(h, [3]));
    File('${root.path}/kept.cbz.json').writeAsStringSync(Gallery(source: 'x', id: 'other', title: 'Other', pages: 1).encode());
    File('${root.path}/kept.cbz.cover').writeAsBytesSync([7, 7]);
    // No info.json inside: the file beside it is all there is.
    File('${root.path}/bare.cbz').writeAsBytesSync(zip(null, [4]));
    File('${root.path}/bare.cbz.json').writeAsStringSync(Gallery(source: 'x', id: '3', title: 'Beside', pages: 2).encode());

    final l = Library(() => root.path, '${d.path}/cache');
    await l.scan();
    expect(l.items.map((i) => i.gallery.title).toSet(), {'Inside', 'Second', 'Beside'});
    expect(File('${root.path}/old.cbz.json').existsSync(), isFalse);
    expect(File('${root.path}/old.cbz.cover').existsSync(), isFalse);
    expect(File('${root.path}/kept.cbz.json').existsSync(), isTrue);
    expect(File('${root.path}/kept.cbz.cover').existsSync(), isTrue);
    expect(File('${root.path}/bare.cbz.json').existsSync(), isTrue);

    final old = l.byKey['x:1']!;
    expect(await (await l.cover(old))!.readAsBytes(), [1, 2], reason: 'page 1 in reading order, from inside');
    expect(p.isWithin(root.path, (await l.cover(old))!.path), isFalse);
    expect(await (await l.cover(l.byKey['x:3']!))!.readAsBytes(), [4]);
    await d.delete(recursive: true);
  });
}
