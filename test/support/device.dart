import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hon/core/db.dart';
import 'package:hon/core/history.dart';
import 'package:hon/core/hon_db.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/core/sync.dart';
import 'package:hon/core/sync_extensions.dart';
import 'package:hon/core/synced_settings.dart';
import 'package:sqlite3/sqlite3.dart';

Gallery title(String id, {int chapters = 5}) => Gallery(source: 'site', id: id, title: 'Title $id', kind: 'series',
    chapters: [for (var i = 1; i <= chapters; i++) Chapter(id: 'c$i', title: 'Chapter $i', number: i.toDouble(), pages: 10)]);
Gallery ch(Gallery g, int n) => g.chapterOf(Chapter(id: 'c$n', title: 'Chapter $n', number: n.toDouble(), pages: 10));

void _ownClock(Database db, double Function() seconds) =>
    db.createFunction(functionName: 'unixepoch', argumentCount: const AllowedArgumentCount(1), directOnly: false, function: (_) => seconds());

/// A device: its own hon.db, library and history, and a clock that's [off] by some.
class Device {
  Device._(this.db, this.shelf, this.history, List<SyncedStore> more) : sync = Sync(shelf, history, [SyncedSettings(history.settings), ...more]);
  final Db db;
  final Shelf shelf;
  final History history;
  final Sync sync;
  Settings get settings => history.settings;
  Duration off = Duration.zero;

  /// Its clock moves on in steps this long, so much of what it does has the same time.
  Duration step = const Duration(microseconds: 1);
  final _seen = <Device, int>{};

  static Future<Device> make({bool on = true, Settings? settings, Db? file, List<SyncedStore> more = const []}) async {
    final db = file ?? Db.memory(honSchema), d = Device._(db, Shelf(db: db), History(db, settings ?? Settings()), more);
    if (file == null) await db.change(_ownClock, () => DateTime.now().add(d.off).microsecondsSinceEpoch ~/ d.step.inMicroseconds * d.step.inMicroseconds / 1e6);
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
      'settings': {for (final k in const ['rules', 'disabledLists', 'bl.adultTags', 'tabs', 'savedSearches', 'catalogue.tabs']) k: k == 'disabledLists' ? (settings.disabledLists.toList()..sort()) : jsonEncode(settings.raw(k) ?? (k == 'bl.adultTags' ? null : const []))},
      'latest': [for (final e in history.latest) e.key],
    }.toString();
  }

  Progress? at(Gallery g) => history.of(g);
}

/// Extensions with nothing behind them: what each repo has, and how each is set up.
class FakeExtensions extends ChangeNotifier implements SyncedExtensions {
  final repos = <String, Object?>{}, extensions = <String, Map<String, Object?>>{};

  /// What can't be installed, with why; those signed in to.
  final broken = <String, String>{}, signedInTo = <String>{};

  /// Every install and uninstall done for another device.
  final done = <String>[];

  /// While set, an install waits for it between being there and being set up, as a real one does.
  Future<void>? slow;
  /// Done by the user while its file is next saved.
  void Function()? onSave;
  var reads = 0, _stamp = 0;

  void change(void Function() f) {
    f();
    _stamp++;
    notifyListeners();
  }

  /// The user's own.
  void install(String id, [String append = '']) => change(() => extensions[id] = {'name': 'The $id', 'append': append});
  void remove(String id) => change(() => extensions.remove(id));

  @override
  Things get things => {SyncedExtensions.repos: {...repos}, SyncedExtensions.extensions: {for (final e in extensions.entries) e.key: {...e.value}}};
  @override
  Set<String> get off => const {};
  @override
  Object get stamp => _stamp;
  @override
  bool get whole => true;
  @override
  bool get atOnce => false;
  @override
  Future<bool> save() async {
    final then = onSave;
    onSave = null;
    then?.call();
    return true;
  }

  @override
  void put(Things all) => throw UnsupportedError('Takes time');
  @override
  Future<Map<String, String>> readRepos() async {
    reads++;
    return const {};
  }

  @override
  Future<String?> follow(Waiting w, Map<String, String> failed) async {
    final Waiting(:kind, :id, :value) = w;
    if (kind == SyncedExtensions.repos) {
      change(() => value == null ? repos.remove(id) : repos.putIfAbsent(id, () => value));
    } else if (value is! Map) {
      done.add('-$id');
      remove(id);
    } else {
      if (broken[id] case final why? when !has(id)) return why;
      if (!has(id)) {
        done.add('+$id');
        change(() => extensions[id] = {'name': 'The $id', 'append': ''});
        await slow;
      }
      change(() => extensions[id] = {...value.cast<String, Object?>()});
    }
    return null;
  }

  @override
  bool has(String id) => extensions.containsKey(id);
  @override
  bool signedIn(String id) => signedInTo.contains(id);
  @override
  String nameOf(String id) => 'The $id';
}

/// Time passes, so what's done next is later on every clock.
Future<void> later() => Future.delayed(const Duration(milliseconds: 3));

Future<void> swap(Device a, Device b) async {
  await a.from(b);
  await b.from(a);
}
