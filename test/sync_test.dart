import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/db.dart';
import 'package:hon/core/hon_db.dart';
import 'package:hon/core/history.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/core/sync.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

Gallery title(String id, {int chapters = 5}) => Gallery(source: 'site', id: id, title: 'Title $id', kind: 'series',
    chapters: [for (var i = 1; i <= chapters; i++) Chapter(id: 'c$i', title: 'Chapter $i', number: i.toDouble(), pages: 10)]);
Gallery ch(Gallery g, int n) => g.chapterOf(Chapter(id: 'c$n', title: 'Chapter $n', number: n.toDouble(), pages: 10));

void _ownClock(Database db, double Function() seconds) =>
    db.createFunction(functionName: 'unixepoch', argumentCount: const AllowedArgumentCount(1), directOnly: false, function: (_) => seconds());

/// A device: its own hon.db, library and history, and a clock that's [off] by some.
class Device {
  Device._(this.db, this.shelf, this.history) : sync = Sync(shelf, history);
  final Db db;
  final Shelf shelf;
  final History history;
  final Sync sync;
  Duration off = Duration.zero;

  /// Its clock moves on in steps this long, so much of what it does has the same time.
  Duration step = const Duration(microseconds: 1);
  final _seen = <Device, int>{};

  static Future<Device> make({bool on = true}) async {
    final db = Db.memory(honSchema), d = Device._(db, Shelf(db: db), History(db, Settings()));
    await db.change(_ownClock, () => DateTime.now().add(d.off).microsecondsSinceEpoch ~/ d.step.inMicroseconds * d.step.inMicroseconds / 1e6);
    await d.shelf.load();
    await d.history.load();
    if (on) await d.sync.start();
    return d;
  }

  /// Takes what's new of [o].
  Future<Taken> from(Device o, {bool joining = false, bool removals = true}) async {
    final c = await o.sync.changes(since: _seen[o] ?? 0);
    final t = await sync.take(c.bytes, joining: joining, removals: removals);
    if (!t.refused) _seen[o] = c.upTo;
    return t;
  }

  /// Everything the user would see of it.
  Future<Object> state() async {
    await history.flush();
    final all = await history.everything();
    return {
      'titles': {for (final k in [...shelf.entries.keys]..sort()) k: ([...shelf.entries[k]!.categories]..sort()).join(',')},
      'categories': [for (final c in shelf.categories) '${c.id} ${c.name} ${c.sort}'],
      'read': {
        for (final k in [...all.keys]..sort())
          if (all[k] case final e?) k: (e.page, e.within, e.at, e.marked, e.hidden, History.isFinished(e, e.pages)),
      },
      'latest': [for (final e in history.latest) e.key],
    }.toString();
  }

  Progress? at(Gallery g) => history.of(g);
}

/// Everything [d] tells the others.
Future<Map<String, dynamic>> said(Device d) async => jsonDecode(utf8.decode(gzip.decode((await d.sync.changes()).bytes))) as Map<String, dynamic>;

/// Time passes, so what's done next is later on every clock.
Future<void> later() => Future.delayed(const Duration(milliseconds: 3));

Future<void> swap(Device a, Device b) async {
  await a.from(b);
  await b.from(a);
}

const firstSeed = int.fromEnvironment('SYNC_FIRST');
const seeds = int.fromEnvironment('SYNC_SEEDS', defaultValue: 12);

void main() {
  final x = title('x'), y = title('y');

  test('nothing is noted until sync is on, and stopping forgets every note', () async {
    final d = await Device.make(on: false);
    d.shelf.add(x);
    d.history.record(ch(x, 1), 3);
    await d.history.flush();
    expect(await d.sync.on, isFalse);
    List<Object?> tables(Database db, Object? _) => [for (final r in db.select("SELECT name FROM sqlite_master WHERE name LIKE 'sync%'")) r['name']];
    expect(await d.db.read(tables, null), isEmpty);
    await d.sync.start();
    expect(await d.sync.on, isTrue);
    await d.sync.stop();
    expect(await d.db.read(tables, null), isEmpty);
    d.shelf.remove(x.seriesKey);
    await d.db.flush();
    expect(d.db.error, isNull, reason: 'the database is as it was, and writes go on');
  });

  test('titles, categories and places go to the other device, and its own go back', () async {
    final phone = await Device.make(), pc = await Device.make();
    final c = phone.shelf.addCategory('Weekly');
    phone.shelf.add(x, categories: [c.id]);
    phone.history.record(ch(x, 2), 4, within: .5);
    pc.shelf.add(y);
    await swap(pc, phone);
    for (final d in [phone, pc]) {
      expect(d.shelf.entries.keys.toSet(), {'site:x', 'site:y'});
      expect(d.shelf['site:x']!.categories, [c.id]);
      expect(d.shelf.categories.single.name, 'Weekly');
      await d.history.loadSeries('site:x');
      expect(d.at(ch(x, 2))!.spot, (page: 4, within: .5));
      expect((await d.history.latestEntries()).$1.single.gallery.title, 'Title x');
    }
    expect(await pc.state(), await phone.state());
  });

  test('a title removed on one goes on the other, and one added again since stays', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.addAll([x, y]);
    await swap(a, b);
    a.shelf.remove('site:x');
    final t = await b.from(a);
    expect(t.removed, 1);
    expect(b.shelf.entries.keys, ['site:y']);
    a.shelf.remove('site:y');
    await a.db.flush();
    await later();
    b.shelf.remove('site:y');
    b.shelf.add(y);
    await swap(a, b);
    expect(a.shelf.entries.keys, ['site:y']);
    expect(await a.state(), await b.state());
  });

  test('the place left last wins, whichever device hears of it first', () async {
    final a = await Device.make(), b = await Device.make();
    a.history.record(ch(x, 1), 7);
    await a.history.flush();
    await later();
    b.history.record(ch(x, 1), 2);
    await swap(a, b);
    for (final d in [a, b]) {
      await d.history.loadSeries('site:x');
      expect(d.at(ch(x, 1))!.page, 2);
    }
  });

  test('a look back at a chapter read elsewhere leaves it read; marking it unread does not', () async {
    final a = await Device.make(), b = await Device.make();
    b.history.record(ch(x, 1), 1);
    await swap(a, b);
    a.history.record(ch(x, 1), 9);
    await a.history.flush();
    await later();
    b.history.record(ch(x, 1), 0);
    await swap(a, b);
    for (final d in [a, b]) {
      await d.history.loadSeries('site:x');
      expect((d.at(ch(x, 1))!.page, d.history.finished(ch(x, 1))), (0, true));
    }
    await later();
    b.history.markUnread([ch(x, 1)]);
    await swap(a, b);
    for (final d in [a, b]) {
      await d.history.loadSeries('site:x');
      expect(d.at(ch(x, 1)), isNull);
      expect(d.history.finished(ch(x, 1)), isFalse);
    }
  });

  test('a chapter marked unread and opened again at once is unread everywhere', () async {
    final a = await Device.make(), b = await Device.make();
    a.history.record(ch(x, 1), 9);
    await swap(a, b);
    a.history
      ..markUnread([ch(x, 1)])
      ..record(ch(x, 1), 2);
    await swap(a, b);
    for (final d in [a, b]) {
      await d.history.loadSeries('site:x');
      expect((d.at(ch(x, 1))!.page, d.history.finished(ch(x, 1))), (2, false));
    }
  });

  test("taking a title off History's list keeps a place reached elsewhere, and reading on lists it again", () async {
    final a = await Device.make(), b = await Device.make();
    a.history.record(ch(x, 1), 2);
    await swap(a, b);
    await later();
    b.history.record(ch(x, 1), 6);
    await b.history.flush();
    await later();
    await a.history.hide('site:x');
    await swap(a, b);
    for (final d in [a, b]) {
      await d.history.loadSeries('site:x');
      expect((d.at(ch(x, 1))!.page, d.at(ch(x, 1))!.hidden), (6, true));
      expect(d.history.latest, isEmpty);
    }
    await later();
    b.history.record(ch(x, 1), 7);
    await swap(a, b);
    expect(a.history.latest.single.page, 7);
  });

  test('clearing History clears it everywhere and leaves no note of what was read, but not what was read after', () async {
    final a = await Device.make(), b = await Device.make();
    a.history
      ..record(ch(x, 1), 9)
      ..record(ch(y, 1), 9);
    await swap(a, b);
    await later();
    a.history.clear();
    await a.db.flush();
    expect(jsonEncode(await said(a)), isNot(contains('site:x')));
    await later();
    b.history.record(ch(y, 2), 3);
    final t = await b.from(a);
    expect(t.cleared, isTrue);
    await a.from(b);
    for (final d in [a, b]) {
      expect((await d.history.everything()).keys, ['site:y#c2']);
    }
    expect(jsonEncode(await said(b)), isNot(contains('site:x')));
  });

  test('a device that joins keeps all it has, and the others get it, even what they removed long ago', () async {
    final group = await Device.make();
    group.shelf.addAll([x, y]);
    group.history.record(ch(x, 1), 9);
    await group.db.flush();
    await later();
    group.shelf.remove('site:x');
    group.history.markUnread([ch(x, 1)]);
    final mine = group.shelf.addCategory('Weekly');
    group.shelf.setCategories(['site:y'], [mine.id]);
    await group.db.flush();

    final tablet = await Device.make(on: false);
    final theirs = tablet.shelf.addCategory('weekly'), other = tablet.shelf.addCategory('Other');
    tablet.shelf
      ..restore(ShelfEntry(title('x'), DateTime(2024), categories: [theirs.id]))
      ..restore(ShelfEntry(title('y'), DateTime(2024), categories: [other.id]));
    tablet.history.record(ch(x, 1), 9);
    await tablet.sync.start();
    final t = await tablet.from(group, joining: true);
    expect(t.removed, 0);
    await group.from(tablet);
    for (final d in [group, tablet]) {
      expect(d.shelf.entries.keys.toSet(), {'site:x', 'site:y'});
      expect({for (final c in d.shelf.categories) c.name.toLowerCase()}, {'weekly', 'other'});
      expect(d.shelf.categories, hasLength(2));
      final weekly = d.shelf.categories.firstWhere((c) => c.name.toLowerCase() == 'weekly').id;
      expect(d.shelf['site:x']!.categories, [weekly]);
      expect(d.shelf['site:y']!.categories.toSet(), {weekly, other.id});
      await d.history.loadSeries('site:x');
      expect(d.history.finished(ch(x, 1)), isTrue);
    }
    expect(await group.state(), await tablet.state());
  });

  test('old changes sent again change nothing', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.addAll([x, y]);
    a.history.record(ch(x, 1), 3);
    final old = (await a.sync.changes()).bytes;
    await b.sync.take(old);
    a.shelf.remove('site:x');
    a.history.record(ch(x, 1), 8);
    await b.from(a);
    final now = await b.state();
    final t = await b.sync.take(old);
    expect((t.added, t.removed, t.readings), (0, 0, 0));
    expect(await b.state(), now);
  });

  test('an empty device takes nothing away', () async {
    final a = await Device.make(), empty = await Device.make();
    a.shelf.addAll([x, y]);
    a.history.record(ch(x, 1), 3);
    final before = await a.state();
    await a.from(empty);
    expect(await a.state(), before);
  });

  test('removing much of the library at once waits for an OK, and changes nothing until then', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.addAll([for (var i = 0; i < 30; i++) title('t$i')]);
    await b.from(a);
    for (var i = 0; i < 11; i++) {
      a.shelf.remove('site:t$i');
    }
    a.shelf.add(x);
    final before = await b.state();
    var t = await b.from(a, removals: false);
    expect((t.refused, t.removed), (true, 11));
    expect(await b.state(), before);
    t = await b.from(a);
    expect((t.refused, t.removed, b.shelf.entries.length), (false, 11, 20));
  });

  test("a category's layout, downloads and favorites stay the device's own", () async {
    final a = await Device.make(), b = await Device.make();
    final c = a.shelf.addCategory('Weekly');
    await b.from(a);
    b.shelf.category(c.id)!
      ..display = 'list'
      ..autoDownload = true;
    b.shelf.category(c.id)!.sort = 'title';
    b.shelf.categoryChanged(b.shelf.category(c.id)!);
    await a.from(b);
    expect((a.shelf.category(c.id)!.sort, a.shelf.category(c.id)!.display, a.shelf.category(c.id)!.autoDownload), ('title', '', false));
    await later();
    a.shelf.renameCategory(c.id, 'Every week');
    await b.from(a);
    expect((b.shelf.category(c.id)!.name, b.shelf.category(c.id)!.display, b.shelf.category(c.id)!.autoDownload), ('Every week', 'list', true));
  });

  test('a slow clock loses nothing: what is done after hearing of a change is later than it', () async {
    final a = await Device.make(), slow = await Device.make();
    slow.off = const Duration(hours: -5);
    a.shelf.add(x);
    a.history.record(ch(x, 1), 3);
    await slow.from(a);
    slow.shelf.remove('site:x');
    slow.history.record(ch(x, 1), 8);
    await a.from(slow);
    expect(a.shelf.entries, isEmpty);
    await a.history.loadSeries('site:x');
    expect(a.at(ch(x, 1))!.page, 8);
  });

  test('changes from a clock days ahead, or damaged ones, are refused whole', () async {
    final a = await Device.make(), b = await Device.make();
    b.off = const Duration(days: 40);
    b.shelf.add(x);
    await expectLater(a.from(b), throwsA(isA<WrongClock>()));
    b.off = Duration.zero;
    final c = await said(await Device.make());
    for (final bad in <Map<String, dynamic>>[
      {},
      {...c, 'version': 99},
      {...c, 'titles': [{'key': 'site:x', 'at': 5, 'by': 'z', 'cats': [[], 5, 'z'], 'added': 1, 'gallery': title('other').toJson()}]},
      {...c, 'readings': [{'series': 'site:x', 'chapter': 'c1', 'at': 'soon', 'by': 'z'}]},
      {...c, 'categories': [{'id': 'c1', 'at': 5, 'by': 'z', 'value': []}]},
    ]) {
      await expectLater(a.sync.take(gzip.encode(utf8.encode(jsonEncode(bad))) as Uint8List), throwsFormatException);
    }
    final whole = (await (await Device.make()).sync.changes()).bytes;
    await expectLater(a.sync.take(Uint8List.sublistView(whole, 0, whole.length ~/ 2)), throwsFormatException);
    expect(a.shelf.entries, isEmpty);
    expect(a.db.error, isNull);
  });

  test("the user's own files stay out, and so does reading while history is off", () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.add(Gallery(source: 'local', id: 'mine', title: 'Mine', kind: 'series'));
    a.shelf.add(x);
    a.history.record(ch(x, 1), 3);
    b.history.settings.set('priv.history', false);
    await b.from(a);
    expect(b.shelf.entries.keys, ['site:x']);
    expect(await b.history.everything(), isEmpty);
  });

  test('a page turned while changes come in is kept, and so is an edit of the library', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.addAll([x, y]);
    await swap(a, b);
    a.shelf.remove('site:x');
    a.history.record(ch(x, 1), 9);
    final coming = b.from(a);
    b.history.record(ch(x, 2), 5);
    b.shelf.add(title('z'));
    await coming;
    await swap(a, b);
    expect(b.shelf.entries.keys.toSet(), {'site:y', 'site:z'});
    expect((await b.history.everything()).keys.toSet(), {'site:x#c1', 'site:x#c2'});
    expect(await a.state(), await b.state());
  });

  test('what was noted survives a restart', () async {
    final dir = Directory.systemTemp.createTempSync('hon-sync');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = p.join(dir.path, 'hon.db');
    var db = await Db.open(file, honSchema);
    var shelf = Shelf(db: db);
    await shelf.load();
    final h = History(db, Settings());
    await h.load();
    await Sync(shelf, h).start();
    shelf.add(x);
    await db.close();
    db = await Db.open(file, honSchema);
    addTearDown(db.close);
    shelf = Shelf(db: db);
    await shelf.load();
    shelf.remove('site:x');
    final h2 = History(db, Settings());
    await h2.load();
    final c = jsonDecode(utf8.decode(gzip.decode((await Sync(shelf, h2).changes()).bytes))) as Map;
    expect([for (final t in c['titles'] as List) ((t as Map)['key'], t.containsKey('gallery'))], [('site:x', false)]);
  });

  // Whatever is done where, and in whatever order it's passed on, all end the same.
  for (var seed = firstSeed; seed < firstSeed + seeds; seed++) {
    test('three devices agree after random changes passed on at random ($seed)', () async {
      final r = Random(seed), all = [for (var i = 0; i < 3; i++) await Device.make()];
      all[1].off = const Duration(hours: -3);
      all[2]
        ..off = const Duration(minutes: 40)
        ..step = const Duration(milliseconds: 50);
      if (seed.isOdd) all[0].step = const Duration(milliseconds: 50);
      T one<T>(Iterable<T> l) => l.elementAt(r.nextInt(l.length));
      final titles = [for (var i = 0; i < 4; i++) title('t$i')];
      for (var i = 0; i < 120; i++) {
        final d = one(all), t = one(titles), c = ch(t, 1 + r.nextInt(3));
        switch (r.nextInt(13)) {
          case 0 || 1: d.shelf.add(t);
          case 2: d.shelf.remove(t.seriesKey);
          case 3 || 4 || 5: d.history.record(c, r.nextInt(10));
          case 6: d.history.markRead([c]);
          case 7: d.history.markUnread([c]);
          case 8: await d.history.hide(t.seriesKey);
          case 9: r.nextInt(4) == 0 ? d.history.clear() : d.shelf.addCategory('Category ${r.nextInt(4)}');
          case 10 when d.shelf.categories.isNotEmpty: d.shelf.deleteCategory(one(d.shelf.categories).id);
          case 11 when d.shelf.categories.isNotEmpty && d.shelf.entries.isNotEmpty:
            d.shelf.setCategories([one(d.shelf.entries.keys)], [one(d.shelf.categories).id]);
          case 12: await d.from(one(all.where((o) => o != d)));
        }
        if (r.nextInt(3) == 0) await d.history.flush();
      }
      for (var round = 0; round < 3; round++) {
        for (final a in all) {
          for (final b in all) {
            if (a != b) await a.from(b);
          }
        }
      }
      expect(await all[1].state(), await all[0].state());
      expect(await all[2].state(), await all[0].state());
      // Nothing is left to say: another round moves nothing.
      final quiet = await all[0].from(all[1]);
      expect((quiet.added, quiet.removed, quiet.readings), (0, 0, 0));
      // What's in memory is what's in the file.
      final shown = await all[0].state();
      await all[0].shelf.reload();
      await all[0].history.reload();
      expect(await all[0].state(), shown);
    });
  }
}
