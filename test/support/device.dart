import 'package:hon/core/db.dart';
import 'package:hon/core/history.dart';
import 'package:hon/core/hon_db.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/core/sync.dart';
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

/// Time passes, so what's done next is later on every clock.
Future<void> later() => Future.delayed(const Duration(milliseconds: 3));

Future<void> swap(Device a, Device b) async {
  await a.from(b);
  await b.from(a);
}
