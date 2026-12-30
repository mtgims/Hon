import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/naming.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/store.dart';
import 'package:path/path.dart' as p;

Gallery g({String source = 'site', String title = 'A Title', List<String> tags = const [], int pages = 20}) =>
    Gallery(source: source, id: '123/abcdefabcd', title: title, pages: pages, tags: tags.map(Tag.parse).toList());

void main() {
  test('an answer larger than the cap fails instead of filling memory', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((r) async {
      for (var i = 0; i < (r.uri.path == '/big' ? 48 : 1); i++) {
        r.response.add(List.filled(64 << 10, 7));
        await r.response.flush();
      }
      await r.response.close();
    });
    final net = Net()..maxBytes = 1 << 20;
    addTearDown(net.reset);
    expect((await net.get(Uri.parse('http://127.0.0.1:${server.port}/small'))).bytes, hasLength(64 << 10));
    await expectLater(net.get(Uri.parse('http://127.0.0.1:${server.port}/big')),
        throwsA(isA<NetException>().having((e) => e.message, 'message', contains('too large'))));
  });

  group('blacklist', () {
    test('ships empty and hides nothing', () {
      final s = Settings();
      expect(s.rules, isEmpty);
      expect(s.tabs, isEmpty);
      for (final t in [['tag:anything'], ['female:glasses', 'male:hat'], <String>[]]) {
        expect(s.verdict(g(tags: t), 'browse').action, isNull);
      }
    });
    test('adult content shows until the user hides or blurs it', () {
      final s = Settings()..adultSource = (id) => id == 'adults';
      BlAction? on(Gallery x, [String where = 'browse']) => s.verdict(x, where).action;
      final tagged = g(tags: ['genre:Smut']), rated = g(tags: ['rating:pornographic']), site = g(source: 'adults'), plain = g(tags: ['genre:Romance', 'genre:Ecchi', 'genre:Mature']);
      for (final x in [tagged, rated, site, plain]) {
        expect(on(x), isNull);
      }
      s.set('bl.adult', 'hide');
      expect([on(tagged), on(rated), on(site), on(plain)], [BlAction.hide, BlAction.hide, BlAction.hide, null]);
      expect(on(tagged, 'library'), isNull, reason: 'the library is left alone until its own switch is on');
      s.set('bl.adult', 'blur');
      expect(on(tagged), BlAction.blur);
      s.set('bl.enabled', false);
      expect(on(tagged), isNull);
    });
    test('the tags that count as adult are the user\'s to change', () {
      final s = Settings()..set('bl.adult', 'hide')..set('bl.adultTags', ' Ecchi, genre:gore ,');
      BlAction? on(List<String> tags) => s.verdict(g(tags: tags), 'browse').action;
      expect(on(['genre:ecchi']), BlAction.hide);
      expect(on(['genre:Gore']), BlAction.hide);
      expect(on(['tag:gore']), isNull);
      expect(on(['genre:hentai']), isNull);
      s.set('bl.adultTags', '');
      expect(on(['genre:ecchi']), isNull);
    });
    test('an allow rule wins over hidden adult content, a stronger rule over blurred', () {
      final s = Settings()..set('bl.adult', 'hide');
      s.rules = [BlRule(pattern: 'kept', action: BlAction.allow)];
      expect(s.verdict(g(tags: ['tag:hentai', 'tag:kept']), 'browse').action, isNull);
      s.rules = [BlRule(pattern: 'hentai', action: BlAction.dim)];
      expect(s.verdict(g(tags: ['tag:hentai']), 'browse').action, BlAction.hide);
      s
        ..set('bl.adult', 'blur')
        ..rules = [BlRule(pattern: 'hentai')];
      expect(s.verdict(g(tags: ['tag:hentai']), 'browse').action, BlAction.hide);
    });
    test('searches of many sources leave out an adult one only while all it has is hidden', () {
      final s = Settings()..adultSource = (id) => id == 'adults';
      expect(s.skipsSource('adults'), isFalse);
      s.set('bl.adult', 'blur');
      expect(s.skipsSource('adults'), isFalse);
      s.set('bl.adult', 'hide');
      expect([s.skipsSource('adults'), s.skipsSource('site')], [true, false]);
      s.rules = [BlRule(pattern: 'kept', action: BlAction.allow, sources: {'site'})];
      expect(s.skipsSource('adults'), isTrue);
      s.rules = [BlRule(pattern: 'kept', action: BlAction.allow)];
      expect(s.skipsSource('adults'), isFalse);
      s.rules = [];
      s.set('bl.browse', false);
      expect(s.skipsSource('adults'), isFalse);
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
      expect(RuleSet(rules).judge(g(tags: ['tag:a'])).action, BlAction.hide);
      expect(RuleSet(rules).judge(g(tags: ['tag:a', 'tag:b'])).action, isNull);
      expect(RuleSet(rules, {'L'}).judge(g(tags: ['tag:a'])).action, BlAction.blur);
    });
    test('thousands of rules judge as each rule alone would, in the list’s order', () {
      final r = Random(5), words = ['Ab', 'ab', 'a b', 'bc', 'c', 'ABC', 'x:c', 'tag:ab', 'artist:bc', '12', 'aΣ', 'ας', 'İb', ''];
      T one<T>(List<T> l) => l[r.nextInt(l.length)];
      for (var round = 0; round < 300; round++) {
        final rules = [
          for (var i = r.nextInt(40); i >= 0; i--)
            () {
              final f = one(BlField.values), m = one(BlMatch.values), w = one(words);
              return BlRule(
                list: one(['A', 'B']),
                field: f,
                match: m,
                pattern: numericFields.contains(f) ? one(['<5', '>=5', '5', 'x']) : m == BlMatch.wildcard ? one(['$w*', '*$w', '*$w*', '$w?', 'a*$w']) : m == BlMatch.regex ? one(['^$w', '$w\$', '(']) : one([w, ' $w ']),
                action: one(BlAction.values),
                sources: one([{}, {}, {'one'}, {'two', 'three'}]),
                enabled: r.nextInt(5) > 0,
                caseSensitive: r.nextInt(3) == 0,
              );
            }(),
        ];
        final off = one([<String>{}, {'B'}]), set = RuleSet(rules, off);
        for (var i = 0; i < 20; i++) {
          final x = Gallery(source: one(['one', 'two']), id: one(['12/ab', 'c']), title: one(words), titleAlt: one(words), uploader: one(words), category: one(words),
              pages: r.nextInt(10), favorites: r.nextInt(10), tags: [for (var k = r.nextInt(5); k > 0; k--) Tag(one(['tag', 'artist', 'language', 'category', 'x']), one(words))]);
          final own = [for (final b in rules) if (!off.contains(b.list) && b.matches(x)) b];
          BlRule? of(BlAction a) => own.where((b) => b.action == a).firstOrNull;
          final want = of(BlAction.allow) ?? of(BlAction.hide) ?? of(BlAction.blur) ?? of(BlAction.dim);
          final got = set.judge(x);
          expect(got.rule, same(want));
          expect(got.action, want == null || want.action == BlAction.allow ? isNull : want.action);
        }
      }
    });
    test('judging follows a rule turned off, a list turned off and a new rule', () {
      final s = Settings()..rules = [BlRule(pattern: 'a', list: 'L')];
      BlAction? now() => s.verdict(g(tags: ['tag:a']), 'browse').action;
      expect(now(), BlAction.hide);
      s.disabledLists = {'L'};
      expect(now(), isNull);
      s.disabledLists = {};
      expect(now(), BlAction.hide);
      s.rules.first.enabled = false;
      s.rules = [...s.rules];
      expect(now(), isNull);
      s.rules = [...s.rules, BlRule(pattern: 'A', action: BlAction.dim)];
      expect(now(), BlAction.dim);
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
      expect(expandFolder('{source}/{title}', g(title: '../../x')), ['site', '_._.._x']);
      expect(expandFolder('', g()), ['site 123']);
    });
    test('long titles keep the id', () {
      final s = expandFolder('{title} [{id}]', g(title: 'あ' * 300)).single;
      expect(s, endsWith('[123]'));
      expect(utf8.encode(s).length, lessThanOrEqualTo(180));
    });
    test('page always present', () => expect(expandFile('x', g(), 4), 'x005'));
    test('a long title never cuts off the page number, wherever it is', () {
      for (final template in ['{title} {page}', '{title}', '${'w' * 300}{page}', '{title} ${'w' * 300} {page} end']) {
        final names = [for (var i = 0; i < 30; i++) expandFile(template, g(title: 'あ' * 300), i)];
        expect(names.toSet(), hasLength(30), reason: template);
        expect(names.last, contains('030'), reason: template);
        expect(names.every((n) => utf8.encode(n).length <= 200), isTrue, reason: template);
      }
    });
    test('a name in a title is left as it is', () => expect(expandFile('{title} {page}', g(title: 'The {id} of {page}'), 0), 'The {id} of {page} 001'));
    test('titles that start with a dot are not hidden; a dot typed in the template is meant', () {
      expect(expandFolder('{title} [{id}]', g(title: '.hack//SIGN')), ['_hack__SIGN [123]']);
      expect(expandFolder('.manga/{title}', g(title: '...')), ['.manga', '_']);
      expect(expandFolder('.{title}', g(title: 'x')), ['.x']);
      expect(expandFolder('../{title}', g(title: 'x')), ['_', 'x']);
    });
    test('long chapter names keep their number and id', () {
      final s = Gallery(source: 'x', id: 's', title: 'S', kind: 'series');
      Gallery c(String id, String end) => s.chapterOf(Chapter(id: id, title: '${'long ' * 60}$end', number: 12.5));
      expect(expandChapter('{chapter} {number}', c('a', 'one'), 0), endsWith(' 012.5'));
      expect(expandChapter('{number} {chapter}', c('a', 'one'), 0, withId: true), allOf(startsWith('012.5 long'), endsWith('[a]')));
      final far = [for (final x in ['1', '2']) expandChapter('{number} {chapter}', c('${'path-' * 60}$x', 'same'), 0, withId: true)];
      expect(far.toSet(), hasLength(2), reason: 'ids too long to fit are still told apart');
      expect(far.every((n) => utf8.encode(n).length <= 180), isTrue);
    });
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
    s.set('theme.mode', 'system');
    s.set('grid.width', width.toInt()); // an int equal to the double default
    expect(s.isDefault('theme.mode'), isTrue);
    expect(s.isDefault('grid.width'), isTrue);
    final spanish = Settings()..import({'keys': {'next': ['Espacio', 'Ctrl+Mayús+J'], 'app.back': ['Alt+Espacio']}});
    expect(spanish.keysFor('next'), ['Space', 'Ctrl+Shift+J'], reason: 'added in Spanish before keys were kept in English');
    expect(spanish.keysFor('app.back'), ['Alt+Space']);
    s.setKeys('next', ['N']);
    s.setKeys('next', [...defaultKeys['next']!]);
    expect(s.raw('keys'), isNull);
    // Files from older versions stored defaults: they load as default.
    await File('${d.path}/old.json').writeAsString('{"nav.badges": true, "grid.width": $width, "reader.mode": "rtl"}');
    final old = Settings(JsonFile('${d.path}/old.json'));
    await old.load();
    expect(old.isDefault('nav.badges'), isTrue);
    expect(old.isDefault('grid.width'), isTrue);
    expect(old.s('reader.mode'), 'rtl'); // a real choice is kept
  });

  test("a new install follows the system's theme; one from before that was the default stays dark until changed", () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    Future<Settings> open(String name) async {
      final s = Settings(JsonFile('${d.path}/$name.json'));
      await s.load();
      return s;
    }

    expect((await open('none')).s('theme.mode'), 'system');

    // As Hon 1.4.1 saves them: what's at its default isn't there.
    const before = {'about.seen': '1.4.1', 'reader.mode': 'rtl'};
    await File('${d.path}/before.json').writeAsString(jsonEncode(before));
    var s = await open('before');
    expect(s.s('theme.mode'), 'dark');
    s.set('theme.mode', 'system');
    await s.flush();
    s = await open('before');
    expect(s.s('theme.mode'), 'system', reason: 'their own pick now');
    expect(s.s('reader.mode'), 'rtl');

    final to = Settings()..import({...before});
    expect(to.s('theme.mode'), 'dark', reason: 'an export from then');
    to.import(s.export());
    expect(to.s('theme.mode'), 'system', reason: 'an export from now');
    to.fromBackup({...before}, add: false);
    expect(to.s('theme.mode'), 'dark');
    final added = Settings()..fromBackup({...before}, add: true);
    expect(added.s('theme.mode'), 'system', reason: 'a default isn\'t added over what this device has');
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
    expect(t.s('theme.mode'), 'system');
    expect(t.rules.single.pattern, 'p');
    await d.delete(recursive: true);
  });

  test('settings can never be removed from navigation', () {
    final s = Settings()..nav = [];
    expect(s.nav, contains('settings'));
    expect(s.nav.length, greaterThanOrEqualTo(2));
  });

  test('navigation starts at the library; Extensions is a section', () {
    final s = Settings();
    expect(s.nav.first, 'library');
    expect(s.nav, containsAll(['home', 'blacklist', 'extensions']));
    expect(s.nav, isNot(contains('favorites')), reason: 'on each source\'s page instead');
    expect(s.nav, isNot(contains('search')), reason: "Browse's bar instead");
    expect(s.nav, isNot(contains('feeds')), reason: 'optional');
    expect(allSections, containsAll(['favorites', 'search', 'feeds']));
  });

  test('an order saved before Extensions was a section gets it, once', () {
    final s = Settings()..import({'nav': ['home', 'favorites', 'library', 'settings']});
    expect(s.nav, ['home', 'feeds', 'favorites', 'library', 'updates', 'extensions', 'settings']);

    s.nav = [...s.nav]..remove('extensions');
    expect(s.nav, ['home', 'feeds', 'favorites', 'library', 'updates', 'settings']);
    final again = Settings()..import(s.export());
    expect(again.nav, isNot(contains('extensions')));
  });

  // Browse's tabs became the Feeds section: an order saved before keeps them in reach.
  test('an order saved before Feeds gets it beside Browse, once', () {
    final s = Settings()..import({'nav': ['library', 'home', 'search', 'settings'], 'navVersion': 3});
    expect(s.nav, ['library', 'home', 'feeds', 'search', 'settings']);
    s.nav = [...s.nav]..remove('feeds');
    expect((Settings()..import(s.export())).nav, isNot(contains('feeds')));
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
    final l = Library(() => root.path);
    await l.scan();
    expect(l.items.map((i) => i.gallery.title).toSet(), {'a', 'c'});
    final cbz = l.items.firstWhere((i) => i.isArchive);
    final pages = await l.pages(cbz);
    expect(pages.length, 3);
    expect((await pages[1].read()).single, 3); // natural order
    expect(await File('${d.path}/evil.png').exists(), isFalse);
    await l.delete(l.items.firstWhere((i) => !i.isArchive));
    expect(await File('${root.path}/a/notes.txt').exists(), isTrue);
    await d.delete(recursive: true);
  });

  test('library: .nomedia is made, kept out of the library and removed when turned off', () async {
    final d = await Directory.systemTemp.createTemp();
    final root = '${d.path}/not yet';
    await markNoMedia(root, true);
    final f = File('$root/.nomedia');
    expect(await f.length(), 0);
    await Directory('$root/a').create();
    await File('$root/a/1.png').writeAsBytes([1]);
    final l = Library(() => root);
    await l.scan();
    expect(l.items.map((i) => i.gallery.title), ['a']);
    await markNoMedia(root, false);
    expect(await f.exists(), isFalse);
    await markNoMedia(root, false);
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

    final l = Library(() => root.path);
    await l.scan();
    expect(l.items.map((i) => i.gallery.title).toSet(), {'Inside', 'Second', 'Beside'});
    expect(File('${root.path}/old.cbz.json').existsSync(), isFalse);
    expect(File('${root.path}/old.cbz.cover').existsSync(), isFalse);
    expect(File('${root.path}/kept.cbz.json').existsSync(), isTrue);
    expect(File('${root.path}/kept.cbz.cover').existsSync(), isTrue);
    expect(File('${root.path}/bare.cbz.json').existsSync(), isTrue);

    final old = l.byKey['x:1']!;
    expect(await (await l.cover(old))!.read(), [1, 2], reason: 'page 1 in reading order, from inside');
    expect(await l.cover(old), isA<ZipPage>());
    expect(await (await l.cover(l.byKey['x:3']!))!.read(), [4]);
    expect(await (await l.cover(l.byKey['x:2']!))!.read(), [7, 7], reason: 'a different cover beside it is still the cover');
    await d.delete(recursive: true);
  });

  test('library: archive pages are read from inside, whatever the entry is stored with', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    final root = Directory('${d.path}/lib')..createSync();
    final big = List.generate(200000, (i) => i % 7); // compresses, so it is deflated
    final arc = Archive()
      ..add(ArchiveFile.bytes('01.png', [1, 2, 3])..compression = CompressionType.none)
      ..add(ArchiveFile.bytes('02.png', big))
      ..add(ArchiveFile.bytes('03.png', big.reversed.toList())..compression = CompressionType.bzip2)
      ..add(ArchiveFile.bytes('notes.txt', [0]));
    // A prefix before the zip, as self-extracting archives have.
    File('${root.path}/a.cbz').writeAsBytesSync([...List.filled(100, 0), ...ZipEncoder().encode(arc)]);
    final l = Library(() => root.path);
    await l.scan();
    final pages = await l.pages(l.items.single);
    expect(pages.map((x) => (x as ZipPage).name), ['01.png', '02.png', '03.png']);
    expect((pages[1] as ZipPage).method, 8);
    expect((pages[2] as ZipPage).method, 12);
    expect(await pages[0].read(), [1, 2, 3]);
    expect(await pages[1].read(), big);
    expect(await pages[2].read(), big.reversed.toList());
    expect(await l.cover(l.items.single), pages[0]);
    expect(d.listSync(recursive: true).map((e) => p.relative(e.path, from: d.path)).toSet(), {'lib', 'lib/a.cbz'},
        reason: 'nothing unpacked or copied');

    // The archive is replaced: its pages are new ones, not equal to the old.
    File('${root.path}/a.cbz').writeAsBytesSync(ZipEncoder().encode(Archive()..add(ArchiveFile.bytes('01.png', [9]))));
    File('${root.path}/a.cbz').setLastModifiedSync(DateTime.now().add(const Duration(minutes: 1)));
    final again = await l.pages(l.items.single);
    expect(again.single, isNot(pages[0]));
    expect(await again.single.read(), [9]);
  });

  test('library: damaged or locked archive pages fail as errors', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    final src = '${d.path}/a.cbz';
    File(src).writeAsBytesSync(ZipEncoder(password: 'x').encode(Archive()..add(ArchiveFile.bytes('1.png', [1, 2]))));
    final locked = archivePages(src).single;
    expect(() => readZipPage(locked), throwsFormatException);

    File(src).writeAsBytesSync(ZipEncoder().encode(Archive()..add(ArchiveFile.bytes('1.png', [1, 2]))));
    final page = archivePages(src).single;
    final bytes = File(src).readAsBytesSync()..[page.header] = 0; // breaks the local header's signature
    File(src).writeAsBytesSync(bytes);
    expect(() => readZipPage(page), throwsFormatException);
    final far = ZipPage(src, '1.png', header: 0, packed: 1 << 20, size: 2, method: 0, flags: 0, modified: 0);
    File(src).writeAsBytesSync(ZipEncoder().encode(Archive()..add(ArchiveFile.bytes('1.png', [1, 2]))));
    expect(() => readZipPage(far), throwsFormatException, reason: 'data past the end of the file');
  });

  test('the caches older versions filled with unpacked archives and covers are removed', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    for (final x in ['unpacked/abc/00000.png', 'covers/def', 'images/keep']) {
      File('${d.path}/$x')
        ..createSync(recursive: true)
        ..writeAsBytesSync([1]);
    }
    await Library.dropOldCaches(d.path);
    await Library.dropOldCaches(d.path); // and again, with nothing there
    expect(d.listSync().map((e) => p.basename(e.path)), ['images']);
  });

  test('a chapter is the series with its own key and pages, and both survive JSON', () {
    final series = Gallery(source: 'x', id: 's', title: 'Series', kind: 'series', tags: [Tag.parse('artist:a')], chapters: [
      Chapter(id: 'c1', title: '', number: 1, pages: 10, posted: DateTime.utc(2026, 1, 2)),
      const Chapter(id: 'c1.5', title: 'Extra', number: 1.5),
    ]);
    final back = Gallery.fromJson(jsonDecode(series.encode()) as Map<String, dynamic>);
    expect(back.isSeries, isTrue);
    expect([for (final c in back.chapters) '${c.id} ${c.number} ${c.pages} ${c.posted?.year}'], ['c1 1.0 10 2026', 'c1.5 1.5 0 null']);
    final ch = series.chapterOf(series.chapters.first);
    expect((ch.key, ch.seriesKey, ch.pages, ch.chapterTitle, ch.isSeries, ch.chapters.length), ('x:s#c1', 'x:s', 10, 'Chapter 1', false, 0));
    expect(ch.tags, series.tags);
    final again = Gallery.fromJson(jsonDecode(ch.encode()) as Map<String, dynamic>);
    expect((again.key, again.chapterNumber, again.series.key, again.series.isSeries), ('x:s#c1', 1.0, 'x:s', true));
    expect(Gallery(source: 'x', id: 'g', title: 'G').toJson().keys, isNot(contains('chapter')), reason: 'plain galleries are unchanged');
  });

  test('chapter folders: padded numbers, decimals, titles, and a number from the order', () {
    final s = Gallery(source: 'x', id: 's', title: 'S', kind: 'series');
    expect(expandChapter('{number} {chapter}', s.chapterOf(const Chapter(id: 'a', title: '', number: 7)), 0), '007 Chapter 7');
    expect(expandChapter('{number} {chapter}', s.chapterOf(const Chapter(id: 'a', title: 'Side/story', number: 12.5)), 0), '012.5 Side_story');
    expect(expandChapter('{number} {chapter}', s.chapterOf(const Chapter(id: 'a/b', title: 'Prologue')), 4), '005 Prologue');
    expect(expandChapter('ch {number} [{id}]', s.chapterOf(const Chapter(id: 'a/b', title: '')), 0), 'ch 001 [a_b]');
  });

  test('library: a series folder is one item with its chapters in reading order', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    final root = Directory('${d.path}/lib')..createSync();
    final series = Gallery(source: 'x', id: 's', title: 'Series', kind: 'series', chapters: [
      const Chapter(id: 'c10', title: '', number: 10),
      const Chapter(id: 'c2', title: '', number: 2),
    ]);
    final home = Directory('${root.path}/Series')..createSync();
    File('${home.path}/info.json').writeAsStringSync(series.encode());
    for (final c in series.chapters) {
      final dir = Directory('${home.path}/ch ${c.id}')..createSync();
      File('${dir.path}/001.png').writeAsBytesSync([1]);
      File('${dir.path}/info.json').writeAsStringSync(series.chapterOf(c).encode());
    }
    // One the user dropped in themselves, one still downloading.
    Directory('${home.path}/extra').createSync();
    File('${home.path}/extra/1.png').writeAsBytesSync([2]);
    Directory('${home.path}/partial').createSync();
    File('${home.path}/partial/1.png').writeAsBytesSync([3]);
    File('${home.path}/partial/.incomplete').writeAsStringSync('x:s#c3');
    // A gallery whose info.json says series but holds pages itself stays a gallery.
    final oddDir = Directory('${root.path}/odd')..createSync();
    File('${oddDir.path}/1.png').writeAsBytesSync([4]);
    File('${oddDir.path}/info.json').writeAsStringSync(Gallery(source: 'x', id: 'odd', title: 'Odd', kind: 'series').encode());
    // A series folder with nothing saved in it isn't listed.
    Directory('${root.path}/empty').createSync();
    File('${root.path}/empty/info.json').writeAsStringSync(Gallery(source: 'x', id: 'e', title: 'Empty', kind: 'series').encode());

    final l = Library(() => root.path);
    await l.scan();
    expect(l.items.map((i) => i.gallery.title).toSet(), {'Series', 'Odd'});
    final it = l.items.firstWhere((i) => i.gallery.title == 'Series');
    expect(it.isSeries, isTrue);
    expect(it.chapters.map((c) => c.gallery.key), ['x:s#c2', 'x:s#c10', startsWith('local:')],
        reason: 'by number, then what the series does not list');
    expect(l.byKey['x:s#c10'], same(it.chapters[1]));
    expect(await (await l.cover(it))!.read(), [1]);
    expect(await l.pages(it), isEmpty);
    final odd = l.items.firstWhere((i) => i.gallery.title == 'Odd');
    expect((odd.isSeries, (await l.pages(odd)).length), (false, 1), reason: 'it holds pages, so it is read as the gallery it is');
  });
}
