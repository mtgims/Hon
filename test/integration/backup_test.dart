// A backup made on one device and restored on another, on its own files and through its extension's
// repo.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/auto_backup.dart';
import 'package:hon/core/backup.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/extensions/extensions.dart' show TrustedRepo;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../support/fake_site.dart';
import '../support/harness.dart';

const _garden = '${FakeSite.extensionId}:1';

Gallery _made(String id, String title) => Gallery(source: 'gone.site', id: id, title: title, kind: 'manga', chapters: [Chapter(id: 'a', title: '', number: 1, pages: 10), Chapter(id: 'b', title: '', number: 2, pages: 10)]);

Map<String, dynamic> _inside(Uint8List file) => jsonDecode(utf8.decode(gzip.decode(file))) as Map<String, dynamic>;

Uint8List _file(Object? j) => gzip.encode(utf8.encode(jsonEncode(j))) as Uint8List;

void main() {
  /// A device with a title on the site in “Reading”, its first chapter read and its second left at
  /// page 2, a filter, and the extension set up and signed in.
  Future<Uint8List> onePhone(Harness h) async {
    final a = await h.open();
    final src = await h.install(a);
    final g = await src.detail((await src.search(SearchQuery(text: 'Moonlit'))).items.single);
    a.shelf.add(g, categories: [a.shelf.addCategory('Reading').id]);
    a.history
      ..record(g.chapterOf(g.chapters[0]), 3)
      ..record(g.chapterOf(g.chapters[1]), 1);
    a.settings
      ..rules = [BlRule(pattern: 'rain')]
      ..set('theme.mode', 'light');
    a.extensions.setAppend(FakeSite.extensionId, 'colour');
    a.shelf.noteDeleted(['fake:gone']);
    await a.secrets.set('ext.${FakeSite.extensionId}.cookies', '[{"name":"session","value":"hunter2"}]');
    final file = await a.backups.make();
    await h.close(a);
    return file;
  }

  Future<void> hasIt(App a) async {
    expect(a.shelf.deleted, contains('fake:gone'));
    expect(a.shelf[_garden]?.gallery.title, 'Moonlit Garden');
    expect([for (final c in a.shelf[_garden]!.categories) a.shelf.category(c)?.name], ['Reading']);
    expect([for (final c in await a.shelf.chaptersOf(_garden)) c.id], ['c1', 'c2', 'c3']);
    await a.history.loadSeries(_garden);
    final g = await a.shelf.withStoredChapters(a.shelf[_garden]!.gallery);
    expect(a.history.finished(g.chapterOf(g.chapters[0])), isTrue);
    expect(a.history.of(g.chapterOf(g.chapters[1]))?.page, 1);
    expect(a.history.lastIn(_garden)?.chapter, 'c2');
    expect([for (final r in a.settings.rules) r.pattern], contains('rain'));
    expect(a.extensions.installed[FakeSite.extensionId]?.append, 'colour');
  }

  test('everything is back on a new device, and still there after a restart', () async {
    final h = await Harness.start(), file = await onePhone(h), other = await Harness.start(on: h.site);
    final look = await Backups.look(file);
    expect((look.titles, look.readings, look.categories, look.rules), (1, 2, 1, 1));
    expect(look.extensions, [FakeSite.extensionName]);
    var b = await other.open();
    b.shelf.noteDeleted(['fake:here']);
    expect(await b.restoreBackup(look, add: true), isEmpty);
    await hasIt(b);
    expect(b.shelf.deleted, {'fake:gone', 'fake:here'});
    expect(b.settings.s('theme.mode'), 'light');
    expect(b.sources.keys, contains(FakeSite.extensionId));
    expect([for (final r in b.extensions.repos) r.url], ['${h.site.repoUrl}index.json']);
    await other.close(b);
    b = await other.open();
    await hasIt(b);
    expect((await b.sources[FakeSite.extensionId]!.detail(b.shelf[_garden]!.gallery)).chapters, hasLength(3));
  });

  test('no sign-in, password or proxy login is in the file', () async {
    final h = await Harness.start();
    await onePhone(h);
    final a = await h.open();
    a.settings.set('net.proxy', 'user:hunter2@proxy.example:8080');
    await a.secrets.set('ext.${FakeSite.extensionId}.cookies', '[{"name":"session","value":"hunter2"}]');
    a.extensions.repos.add(TrustedRepo('https://user:hunter2@repo.example/index.json', 'Mine', const []));
    final text = utf8.decode(gzip.decode(await a.backups.make()));
    expect(text, isNot(contains('hunter2')));
    expect(text, allOf(contains('proxy.example:8080'), contains('https://repo.example/index.json')));
  });

  test('adding keeps what was here, and a chapter is where it was read last', () async {
    final h = await Harness.start(), file = await onePhone(h), other = await Harness.start(on: h.site);
    final b = await other.open(), mine = _made('1', 'Only here');
    final src = await other.install(b);
    final g = await src.detail((await src.search(SearchQuery(text: 'Moonlit'))).items.single);
    b.shelf.add(mine);
    b.shelf.add(g, categories: [b.shelf.addCategory('Favorites').id]);
    b.history
      ..record(g.chapterOf(g.chapters[1]), 2)
      ..record(mine.chapterOf(mine.chapters[0]), 4);
    b.settings
      ..rules = [BlRule(pattern: 'snow')]
      ..set('theme.mode', 'dark');
    b.extensions.setAppend(FakeSite.extensionId, 'mine');
    await b.secrets.set('ext.${FakeSite.extensionId}.secret.x', 'kept');

    await b.restoreBackup(await Backups.look(file), add: true);
    expect(b.shelf.entries.keys, unorderedEquals([mine.seriesKey, _garden]));
    expect([for (final c in b.shelf[_garden]!.categories) b.shelf.category(c)?.name], unorderedEquals(['Favorites', 'Reading']));
    await b.history.loadSeries(_garden);
    await b.history.loadSeries(mine.seriesKey);
    expect(b.history.of(g.chapterOf(g.chapters[1]))?.page, 2, reason: 'read here after the backup was made');
    expect(b.history.finished(g.chapterOf(g.chapters[0])), isTrue);
    expect(b.history.of(mine.chapterOf(mine.chapters[0]))?.page, 4);
    expect([for (final r in b.settings.rules) r.pattern], ['snow', 'rain']);
    expect(b.settings.s('theme.mode'), 'dark');
    expect(b.extensions.installed[FakeSite.extensionId]!.append, 'mine');
    expect(b.secrets['ext.${FakeSite.extensionId}.secret.x'], 'kept');

    await b.restoreBackup(await Backups.look(file), add: true);
    expect(b.shelf.entries, hasLength(2), reason: 'the same backup twice adds nothing');
    expect(b.shelf.categories, hasLength(2));
    expect(b.settings.rules, hasLength(2));
  });

  test('replacing leaves only what the backup has, and going back brings the rest again', () async {
    final h = await Harness.start(), file = await onePhone(h), other = await Harness.start(on: h.site);
    var b = await other.open();
    final mine = _made('1', 'Only here');
    b.shelf.add(mine, categories: [b.shelf.addCategory('Favorites').id]);
    b.history.record(mine.chapterOf(mine.chapters[0]), 4);
    b.settings
      ..rules = [BlRule(pattern: 'snow')]
      ..set('backup.every', '24')
      ..set('net.proxy', 'me:secret@home.example:1');

    await b.restoreBackup(await Backups.look(file), add: false);
    await hasIt(b);
    expect(b.settings.s('backup.every'), '24', reason: 'a backup from before they were on would stop them');
    expect(b.shelf.entries.keys, [_garden]);
    expect([for (final c in b.shelf.categories) c.name], ['Reading']);
    expect([for (final r in b.settings.rules) r.pattern], ['rain']);
    expect(b.history.anyIn(mine.seriesKey), isFalse);
    await other.close(b);

    b = await other.open();
    expect(b.shelf.entries.keys, [_garden]);
    final before = (await b.backups.earlier()).single;
    expect(before.titles, 1);
    await b.undoRestore(before);
    expect(b.shelf.entries.keys, [mine.seriesKey]);
    expect([for (final c in b.shelf[mine.seriesKey]!.categories) b.shelf.category(c)?.name], ['Favorites']);
    await b.history.loadSeries(mine.seriesKey);
    expect(b.history.of(mine.chapterOf(mine.chapters[0]))?.page, 4);
    expect([for (final r in b.settings.rules) r.pattern], ['snow']);
    expect(b.settings.s('net.proxy'), 'me:secret@home.example:1');
    expect((await b.backups.earlier()).single.titles, 1, reason: 'what was gone back from is kept in its place');
  });

  test('clearing the history clears it from what was kept too, and going back leaves what was read since', () async {
    final h = await Harness.start(), file = await onePhone(h), other = await Harness.start(on: h.site);
    final b = await other.open(), mine = _made('1', 'Only here');
    b.shelf.add(mine);
    b.history.record(mine.chapterOf(mine.chapters[0]), 4);
    await b.restoreBackup(await Backups.look(file), add: true);
    final kept = File(p.join(other.dir.path, 'data', 'before-restore', (await b.backups.earlier()).single.key));
    expect(_inside(kept.readAsBytesSync())['history'], hasLength(1));
    b.history.clear();
    await poll(() => !_inside(kept.readAsBytesSync()).containsKey('history'));
    b.history.record(mine.chapterOf(mine.chapters[1]), 2);
    await b.undoRestore((await b.backups.earlier()).single);
    expect(b.shelf.entries.keys, [mine.seriesKey]);
    await b.history.loadSeries(mine.seriesKey);
    expect(b.history.of(mine.chapterOf(mine.chapters[1]))?.page, 2);
    expect(b.history.of(mine.chapterOf(mine.chapters[0])), isNull);
  });

  test('without its repo an extension is named with why, and comes with another try', () async {
    final h = await Harness.start(), file = await onePhone(h), other = await Harness.start(on: h.site);
    final b = await other.open(), look = await Backups.look(file);
    h.site.failing['/repo'] = 500;
    final left = await b.restoreBackup(look, add: true);
    expect([for (final x in left) x.name], [FakeSite.extensionName]);
    expect(left.single.why, isNotEmpty);
    expect(b.shelf[_garden]?.gallery.title, 'Moonlit Garden');
    expect(b.extensions.looksOf(FakeSite.extensionId)['name'], FakeSite.extensionName);
    h.site.failing.clear();
    expect(await b.backups.install(look, add: true), isEmpty);
    expect(b.extensions.installed[FakeSite.extensionId]!.append, 'colour');
  });

  test('a repo signed by another key than the backup knows installs nothing', () async {
    final h = await Harness.start(), j = _inside(await onePhone(h)), other = await Harness.start(on: h.site);
    for (final x in [...j['extensions']['repos'] as List, ...j['extensions']['installed'] as List]) {
      (x as Map)['keys'] = ['AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='];
    }
    final b = await other.open();
    expect(await b.restoreBackup(await Backups.look(_file(j)), add: true), hasLength(1));
    expect(b.extensions.installed, isEmpty);
  });

  test('a file that is cut, changed, of another kind or from a newer Hon is refused, and nothing changes', () async {
    final h = await Harness.start(), file = await onePhone(h), j = _inside(file);
    for (final n in [0, 1, 10, file.length ~/ 2, file.length - 1]) {
      await expectLater(Backups.look(Uint8List.sublistView(file, 0, n)), throwsFormatException, reason: '$n bytes');
    }
    for (final (bad, says) in [
      ({...j, 'version': 2}, 'newer version'),
      ({...j, 'format': 'other'}, "isn't a Hon backup"),
      ({...j, 'library': {'entries': [{'gallery': 1}]}}, 'damaged'),
      ({...j, 'history': [{'key': _garden, 'readings': [{'chapter': 'c1', 'page': 'two', 'at': 1}]}]}, 'damaged'),
      ([1], "isn't a Hon backup"),
    ]) {
      await expectLater(Backups.look(_file(bad)), throwsA(isFormatException.having((e) => e.message, 'message', contains(says))));
    }
    expect((await Backups.look(_file({...j, 'later': 1}))).titles, 1, reason: 'what a later Hon adds is left alone');
  });

  test('a restore the database cannot take leaves everything as it was', () async {
    final h = await Harness.start(), file = await onePhone(h), other = await Harness.start(on: h.site);
    final b = await other.open(), mine = _made('1', 'Only here');
    b.shelf.add(mine);
    final look = await Backups.look(file);
    await b.shelf.db.change(_refuseReadings, null);
    await expectLater(b.restoreBackup(look, add: false), throwsStateError);
    expect(b.shelf.entries.keys, [mine.seriesKey]);
    expect(b.settings.rules, isEmpty);
    await b.shelf.db.change(_allowReadings, null);
    b.shelf.add(_made('2', 'After'));
    await other.close(b);
    final again = await other.open();
    expect(again.shelf.entries, hasLength(2));
  });

  group('automatic backups', () {
    late DateTime now;
    late App a;
    late Directory to;
    late AutoBackup auto;
    setUp(() async {
      final h = await Harness.start();
      a = await h.open();
      to = await Directory(p.join(h.dir.path, 'cloud')).create();
      now = DateTime(2026, 12, 1, 8);
      auto = AutoBackup(a.backups, a.settings, library: () => a.root, clock: () => now);
      a.settings
        ..backupDir = to.path
        ..set('backup.every', '24');
    });
    List<String> files() => [for (final f in to.listSync()) p.basename(f.path)]..sort();

    test('one a day, the last five, and other files there stay', () async {
      File(p.join(to.path, 'Hon 2026-01-01 000000 other.honbackup')).writeAsStringSync('another device');
      File(p.join(to.path, 'notes.txt')).writeAsStringSync('mine');
      await auto.saveIfDue();
      expect(files(), hasLength(2), reason: 'an empty library would push out good ones');
      a.shelf.add(_made('1', 'One'));
      await auto.saveIfDue();
      now = now.add(const Duration(hours: 23));
      await auto.saveIfDue();
      expect(files(), hasLength(3));
      for (var i = 0; i < 7; i++) {
        now = now.add(const Duration(days: 1));
        await auto.saveIfDue();
      }
      expect(files(), hasLength(7));
      expect(files(), containsAll(['notes.txt', 'Hon 2026-01-01 000000 other.honbackup']));
      final last = files().where((f) => f.startsWith('Hon 2026-12-09')).single;
      expect((await Backups.look(File(p.join(to.path, last)).readAsBytesSync())).titles, 1);
    });

    test('a folder that is gone is told, isn\'t made again, and the next try saves', () async {
      a.shelf.add(_made('1', 'One'));
      to.deleteSync();
      await auto.saveIfDue();
      expect(auto.error, contains('cloud'));
      expect(to.existsSync(), isFalse);
      to.createSync();
      await auto.retry();
      expect(auto.error, isNull);
      expect(files(), hasLength(1));
      to.deleteSync(recursive: true);
      now = now.add(const Duration(days: 1));
      await auto.saveIfDue();
      expect(auto.error, isNotNull);
      a.settings.set('backup.every', 'off');
      expect(auto.error, isNull);
    });

    test('the library\'s own folder is no place for them', () {
      expect(auto.fits(a.root), isFalse);
      expect(auto.fits(p.join(a.root, 'Series')), isFalse);
      expect(auto.fits(to.path), isTrue);
    });
  });

  test('a backup of version 1 still restores', () async {
    // As written by the first Hon that made them.
    const v1 = {
      'format': 'hon-backup', 'version': 1, 'hon': '1.5.0', 'at': '2026-12-27T10:00:00.000Z',
      'settings': {'theme.mode': 'light'},
      'library': {
        'version': 1, 'all': {'id': 'all', 'name': 'All'}, 'saved': {'id': 'saved', 'name': 'Saved'}, 'categories': [{'id': 'c1', 'name': 'Reading'}],
        'entries': [
          {'gallery': {'source': 'gone.site', 'id': '1', 'title': 'One', 'kind': 'manga', 'chapters': [{'id': 'a', 'title': 'Chapter 1', 'number': 1}]}, 'added': '2026-12-01T08:00:00.000', 'categories': ['c1']},
        ],
      },
      'history': [
        {'key': 'gone.site:1', 'details': {'source': 'gone.site', 'id': '1', 'title': 'One', 'kind': 'manga'}, 'readings': [{'chapter': 'a', 'page': 4, 'at': 1766830000000000, 'pages': 10, 'number': 1}]},
      ],
      'extensions': {'repos': <Object?>[], 'installed': <Object?>[], 'themes': <Object?>[], 'gone': {'gone.site': 'Gone Site'}},
    };
    final h = await Harness.start(), a = await h.open();
    await a.restoreBackup(await Backups.look(_file(v1)), add: false);
    final e = a.shelf['gone.site:1']!;
    expect((e.gallery.title, a.shelf.category(e.categories.single)?.name), ('One', 'Reading'));
    await a.history.loadSeries('gone.site:1');
    expect(a.history.lastIn('gone.site:1')?.page, 4);
    expect(a.settings.s('theme.mode'), 'light');
    expect(a.extensions.looksOf('gone.site')['name'], 'Gone Site');
  });
}

void _refuseReadings(Database db, Object? _) => db.execute("CREATE TRIGGER no BEFORE INSERT ON history BEGIN SELECT RAISE(ABORT, 'no'); END");
void _allowReadings(Database db, Object? _) => db.execute('DROP TRIGGER no');
