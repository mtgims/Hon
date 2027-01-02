import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/extension_engine.dart' show Awake;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show Database;

import 'change.dart';
import 'comic_info.dart';
import 'db.dart';
import 'folder_walk.dart';
import 'l10n.dart';
import 'library.dart';
import 'library_folder.dart' show FolderClosed, LibraryFolder, NotConnected;
import 'library_index.dart';
import 'linked_covers.dart';
import 'local_import.dart';
import 'local_pages.dart';
import 'local_works.dart';
import 'models.dart';
import 'shelf.dart';
import 'work.dart';

/// Why a linked title can't be read now.
enum Missing {
  /// Its folder isn't there: a drive that isn't connected.
  folder,

  /// Its folder is, without it.
  files,
}

class UnusableLink implements Exception {
  final String message;
  const UnusableLink(this.message);
  @override
  String toString() => message;
}

/// A folder of the user's whose titles are read where they are.
class LinkedFolder {
  LinkedFolder(this.id, this.path, this.categories);
  final int id;
  String path;

  /// Where new titles in it go.
  List<String> categories;

  /// Null until it was looked for.
  bool? there;

  /// The system doesn't let Hon open it: Android then shows it without its files.
  bool closed = false;
}

class _Title {
  _Title(this.folder, this.place, this.key, this.kind, {required this.path, required this.first, required this.print, required this.art, required this.added, required this.told, this.lost = false});
  final LinkedFolder folder;

  /// What it goes by in its folder; empty in one that isn't found yet.
  String place;
  final String key;
  final _Kind kind;
  String path, first, print, art;
  final DateTime added;
  bool told, lost;

  bool get series => kind == _Kind.series;
}

/// [split]: a series the user took as separate titles, no title itself.
enum _Kind { series, folder, archive, split }

/// What the user chose for a title found by a search before adding it.
typedef Choice = ({bool on, String title, bool split});

/// Titles read where they are, in folders Hon never writes to. Which there are is kept in hon.db;
/// what was read of their files, which can be read again, in the library's index. Titles are the
/// library's as any other ([Shelf]), with their files in [Library.linked]. Its parts are folders'
/// ids and titles' keys.
class LinkedFolders extends ChangeNotifier with Store {
  LinkedFolders(this._db, this._index, this._shelf, this._library, {this._covers, this._home}) {
    _library
      ..onOpen = open
      ..linkedAway = _away
      ..linkedCover = (it) => _cover(it.gallery.seriesKey);
    _shelf.addListener(_show);
  }
  final Db _db;

  /// Null in tests that keep nothing: then no folder can be added.
  final LibraryIndex? _index;
  final Shelf _shelf;
  final Library _library;
  final LinkedCovers? _covers;
  final LibraryFolder? _home;

  final folders = <LinkedFolder>[];
  final _titles = <String, _Title>{};
  final _splits = <(int, String)>{};

  bool get available => _index != null;

  Future<void> load() async {
    final (rows, titles) = await _db.read(_load, null);
    folders
      ..clear()
      ..addAll([for (final (id, path, categories) in rows) LinkedFolder(id, path, categories)]);
    final byId = {for (final f in folders) f.id: f};
    for (final t in titles) {
      final f = byId[t.$1];
      if (f == null) continue;
      if (t.$4 == _Kind.split.name) {
        _splits.add((f.id, t.$2));
        continue;
      }
      _titles[t.$3] = _Title(f, t.$2, t.$3, _Kind.values.byName(t.$4),
          path: t.$5, first: t.$6, print: t.$7, art: t.$8, added: DateTime.fromMicrosecondsSinceEpoch(t.$9), told: t.$10 != 0, lost: t.$11 != 0);
    }
    _show();
  }

  void _tell(Iterable<Object> parts) => changed(parts);

  int countIn(LinkedFolder f) => _titles.values.where((t) => t.folder == f && _shelf.entries.containsKey(t.key)).length;

  Missing? missing(String key) => switch (_titles[key]) {
        null => null,
        _Title(:final folder) when folder.there == false => Missing.folder,
        _Title(lost: true) => Missing.files,
        _ => null,
      };

  LinkedFolder? folderOf(String key) => _titles[key]?.folder;

  /// The key of the title found before where [w] is now in [f].
  String? keyOf(LinkedFolder f, LocalWork w) => _byPlace(f)[_Into._place(w, f)];

  (int, int, Map<String, String>)? _places;
  Map<String, String> _byPlace(LinkedFolder f) {
    if (_places case (final id, final n, final map)? when id == f.id && n == _titles.length) return map;
    final map = {for (final t in _titles.values) if (t.folder == f) t.place: t.key};
    _places = (f.id, _titles.length, map);
    return map;
  }

  /// The title [key] was found before, also when the user took it out of the library.
  bool knows(String key) => _titles.containsKey(key);

  // What the library shows of them now: those it holds, with the details it has.
  final _shown = <String, LibraryItem>{};
  void _show() {
    final now = <String, LibraryItem?>{};
    for (final t in _titles.values) {
      final g = _shelf.entries[t.key]?.gallery, was = _shown[t.key];
      if (g == null) {
        if (was != null) now[t.key] = null;
      } else if (was == null || !identical(was.gallery, g) || was.path != _at(t)) {
        now[t.key] = _item(t, g, was != null && was.path == _at(t) ? was.chapters : const []);
      }
    }
    for (final key in _shown.keys) {
      if (!_titles.containsKey(key)) now[key] = null;
    }
    _put(now);
  }

  void _put(Map<String, LibraryItem?> now) {
    now.forEach((key, it) {
      if (it == null) {
        _shown.remove(key);
        _open.remove(key);
      } else {
        _shown[key] = it;
      }
    });
    _library.link(now);
  }

  String _at(_Title t) => t.path == '.' ? t.folder.path : p.join(t.folder.path, t.path);
  LibraryItem _item(_Title t, Gallery g, List<LibraryItem> chapters) =>
      LibraryItem(g, _at(t), t.added, chapters: chapters, isArchive: t.kind == _Kind.archive, linked: true);

  // Opening a series

  /// The series whose chapters are in memory, the one opened last at the end.
  final _open = <String, bool>{};
  static const _kept = 32;
  final _opening = <String, Future<void>>{};

  /// Puts [key]'s chapters in the library, reading the files of a title whose chapters aren't known
  /// yet. Those only known by name are read after, so their pages are counted.
  Future<void> open(String key) {
    final t = _titles[key];
    if (t == null || !t.series || !_shown.containsKey(key)) return Future.value();
    if (_open.remove(key) != null) {
      _open[key] = true;
      return Future.value();
    }
    return _opening[key] ??= _loadChapters(t).whenComplete(() {
      _opening.remove(key);
    });
  }

  Future<void> _loadChapters(_Title t) async {
    var parts = await _index!.linkedParts(t.key);
    if (parts.isEmpty) {
      // The index was cleared: what's in the folder is found again.
      await _again(t);
      parts = await _index.linkedParts(t.key);
    }
    // Its drive isn't there: tried again when it's opened next.
    if (parts.isEmpty) return;
    if (!t.told) return _readRest(t, parts);
    await _showChapters(t, parts);
    unawaited(_readRest(t, parts).then((_) {}, onError: (Object _) {}));
  }

  Future<void> _showChapters(_Title t, List<LinkedPart> parts) async {
    final g = _shelf.entries[t.key]?.gallery;
    if (g == null) return;
    var listed = await _shelf.chaptersOf(t.key);
    if (listed.isEmpty) {
      // It was out of the library meanwhile, and its list went.
      await _list(t, parts);
      listed = await _shelf.chaptersOf(t.key);
    }
    final byId = {for (final c in listed) c.id: c};
    if (!identical(_titles[t.key], t) || !_shown.containsKey(t.key)) return;
    final chapters = <LibraryItem>[];
    for (final x in parts) {
      final c = _chapter(x);
      final known = byId[c?.id ?? x.name] ?? c;
      if (known != null) chapters.add(LibraryItem(g.chapterOf(known), p.join(t.folder.path, x.path), t.added, isArchive: !x.folder, linked: true));
    }
    sortChapters(chapters, g);
    _open
      ..remove(t.key)
      ..[t.key] = true;
    final now = <String, LibraryItem?>{t.key: _item(t, g, chapters)};
    while (_open.length > _kept) {
      final old = _open.keys.first, was = _shown[old];
      _open.remove(old);
      if (was != null) now[old] = _item(_titles[old]!, was.gallery, const []);
    }
    _put(now);
  }

  /// What [x] says it is, when it does.
  static Chapter? _chapter(LinkedPart x) => x.about.startsWith('{"hon"') ? Chapter.fromJson((jsonDecode(x.about) as Map)['hon']) : null;

  static LocalPart _part(LinkedPart x, String root, Gallery g) {
    final about = x.about.isEmpty ? const <String, Object?>{} : jsonDecode(x.about) as Map;
    final own = _chapter(x);
    return LocalPart(p.join(root, x.path), x.name,
        folder: x.folder,
        pages: x.pages,
        bytes: 0,
        opened: x.stamp.isNotEmpty,
        comic: about['comic'] == null ? null : _comic(about['comic'] as Map),
        hon: own == null ? null : g.chapterOf(own));
  }

  static ComicInfo _comic(Map j) => ComicInfo(
      title: j['title'] as String? ?? '', language: j['language'] as String? ?? '', number: (j['number'] as num?)?.toDouble(), date: DateTime.tryParse('${j['date']}'));

  final _reading = <String, Future<void>>{};
  Stop? _readingFor;

  /// Reads the chapters of [t] not read yet, or changed since, and lists them anew. In the library
  /// after it, unless it's read [aside].
  Future<void> _readRest(_Title t, List<LinkedPart> parts, {Stop? aside}) async {
    if (t.folder.there == false) return;
    if (_reading[t.key] case final going?) {
      await going.then((_) {}, onError: (Object _) {});
      if (aside == null && !_open.containsKey(t.key)) await _showChapters(t, await _index!.linkedParts(t.key));
      return;
    }
    // One series at a time: the one just opened, not those looked at before.
    if (aside == null) _readingFor?.stop();
    final stop = aside ?? (_readingFor = Stop());
    final run = _readParts(t, parts, stop, show: aside == null);
    _reading[t.key] = run;
    try {
      await run;
    } finally {
      unawaited(_reading.remove(t.key));
    }
  }

  Future<void> _readParts(_Title t, List<LinkedPart> parts, Stop stop, {required bool show}) async {
    final root = t.folder.path, now = [...parts];
    var changed = false;
    for (var i = 0; i < parts.length; i += _slice) {
      final read = await stop.step(_readAway(root, parts.sublist(i, i + _slice > parts.length ? parts.length : i + _slice)));
      for (final (j, x) in read.indexed) {
        if (x == null) continue;
        now[i + j] = x;
        changed = true;
      }
    }
    // Nothing of it could be read.
    if (now.every((x) => x.stamp.isEmpty)) {
      await _lookFor(t.folder);
      return;
    }
    if (changed) await _index!.saveLinked(t.folder.id, parts: {t.key: now});
    if (changed || !t.told) await _list(t, now);
    if (!t.told && now.every((x) => x.stamp.isNotEmpty)) {
      t.told = true;
      _save([t]);
    }
    if (_open.containsKey(t.key) ? changed : show) await _showChapters(t, now);
  }

  static const _slice = 32;

  /// [t]'s chapters, as [parts] say, become the library's. A site's own list stays, with those it
  /// doesn't have.
  Future<void> _list(_Title t, List<LinkedPart> parts) async {
    final g = _shelf.entries[t.key]?.gallery;
    if (g == null) return;
    final found = LocalWork.ofSeries(g.title, [for (final x in parts) if (g.source == 'local' || x.stamp.isNotEmpty) _part(x, t.folder.path, g)]).chapters;
    var all = [...found];
    if (g.source != 'local') {
      final listed = await _shelf.chaptersOf(t.key), have = {for (final c in listed) c.id};
      all = [...listed, for (final c in found) if (!have.contains(c.id)) c];
      if (all.length == listed.length) return;
      if (all.every((c) => c.number != null)) all.sort((a, b) => a.number!.compareTo(b.number!));
    }
    await _shelf.refresh(Gallery.fromJson(g.toJson())..chapters = all, sure: true);
  }

  Future<void> _again(_Title t) async {
    if (!await _lookFor(t.folder)) return;
    final series = _at(t), at = p.dirname(p.join(t.folder.path, t.first));
    await walkFolder(p.isWithin(series, at) || p.equals(series, at) ? series : at, stop: Stop(), onBranch: (b) async {
      for (final w in b.works) {
        if (w.series && w.parts.any((x) => p.equals(p.relative(x.path, from: t.folder.path), t.first))) {
          await _index!.saveLinked(t.folder.id, parts: {t.key: _parts(w, t.folder)});
        }
      }
    });
  }

  static List<LinkedPart> _parts(LocalWork w, LinkedFolder f) => [
        for (final x in w.parts)
          LinkedPart(x.name, p.relative(x.path, from: f.path), folder: x.folder, pages: x.pages, stamp: x.opened ? '?' : '', about: x.opened ? _about(x) : ''),
      ];

  // Looking in the folders

  Future<bool> _lookFor(LinkedFolder f) async {
    final had = _titles.values.any((t) => t.folder == f);
    // A drive that has to wake up takes several seconds; a share that's gone may never answer.
    final (there, closed) = await Awake.within(() async {
      if (!(await _home?.mayOpen(f.path) ?? true)) return (false, true);
      return (await _thereAway(f.path, had), false);
    }(), const Duration(seconds: 30), onTimeout: () => (false, false));
    if (f.there != there || f.closed != closed) {
      f
        ..there = there
        ..closed = closed;
      changed([f.id]);
    }
    return there;
  }

  Future<Exception?> _away(String key) async {
    final f = folderOf(key);
    if (f != null) await _lookFor(f);
    return f == null ? null : whyAway(f);
  }

  /// Why [f] can't be read now, if it can't.
  Exception? whyAway(LinkedFolder f) {
    if (f.there != false) return null;
    final named = _home?.named(f.path) ?? f.path;
    return f.closed ? FolderClosed(named) : NotConnected(named);
  }

  /// Looks for every folder, and in those that came back for what's new.
  Future<void> look() async {
    for (final f in [...folders]) {
      final was = f.there;
      if (await _lookFor(f) && was != true) unawaited(check(f).then((_) {}, onError: (Object _) {}));
    }
  }

  Future<void> checkAll() => Future.wait([for (final f in [...folders]) check(f)]);

  final _checks = <int, (Stop, Future<void>)>{};
  bool checking(LinkedFolder f) => _checks.containsKey(f.id);

  /// Finds what's new in [f], what's gone and what moved. One at a time for each folder.
  Future<void> check(LinkedFolder f) => (_checks[f.id] ??= () {
        final stop = Stop();
        final run = _check(f, stop).whenComplete(() {
          _checks.remove(f.id);
          changed([f.id]);
        });
        return (stop, run);
      }())
      .$2;

  /// [f]'s search for its titles goes on as its check, until [run] ends; the covers and chapters
  /// not read yet come after.
  void goesOn(LinkedFolder f, Stop stop, Future<void> run) {
    _checks[f.id] = (
      stop,
      run.then((_) {}, onError: (Object _) {}).whenComplete(() {
        _checks.remove(f.id);
        changed([f.id]);
        if (!stop.stopped) unawaited(check(f).then((_) {}, onError: (Object _) {}));
      })
    );
  }

  Future<void> _stopCheck(LinkedFolder f) async {
    final c = _checks[f.id];
    if (c == null) return;
    c.$1.stop();
    await c.$2;
  }

  Future<void> _check(LinkedFolder f, Stop stop) async {
    changed([f.id]);
    if (!await _lookFor(f)) return;
    final into = _Into(this, f, await _index!.linkedDirs(f.id));
    try {
      stop.check();
      await walkFolder(f.path, was: (dir) => into.was[_rel(f, dir)]?.$1, stop: stop, onBranch: into.take);
      await into.end();
    } on Stopped {
      return into.flush();
    } on FolderSilent {
      f.there = false;
      return into.flush();
    }
    await _fill(f, stop);
    await _fillCovers(f, stop);
  }

  /// Hon's own downloads name their chapters inside: those of titles never opened are read a few at
  /// a time, so a big folder doesn't keep its drive busy for hours.
  Future<void> _fill(LinkedFolder f, Stop stop) async {
    var left = fillAtOnce;
    for (final t in [..._titles.values]) {
      if (stop.stopped || left <= 0 || f.there == false) return;
      if (t.folder != f || t.told || t.lost || !_shown.containsKey(t.key)) continue;
      final parts = await _index!.linkedParts(t.key);
      left -= parts.length;
      try {
        await _readRest(t, parts, aside: stop);
      } on Exception {
        continue;
      }
    }
  }

  Future<LocalPage?> _cover(String key) async {
    final t = _titles[key];
    return t == null ? null : _covers?.of(key, () => _firstPage(t));
  }

  Future<LocalPage?> _firstPage(_Title t) async {
    if (t.folder.there == false || t.lost) return null;
    if (t.art.isNotEmpty) return FilePage(File(p.join(t.folder.path, t.art)));
    final at = p.join(t.folder.path, t.first);
    return (await _library.pages(LibraryItem(Gallery(source: 'local', id: t.key, title: ''), at, t.added, isArchive: t.kind == _Kind.archive || t.series && isArchiveFile(at)))).firstOrNull;
  }

  /// Every title's cover, for when the drive isn't there.
  Future<void> _fillCovers(LinkedFolder f, Stop stop) async {
    final covers = _covers;
    if (covers == null) return;
    for (final t in [..._titles.values]) {
      if (stop.stopped || f.there == false) return;
      if (t.folder != f || t.lost || !_shown.containsKey(t.key) || await covers.has(t.key)) continue;
      if (await covers.of(t.key, () => _firstPage(t)) != null) {
        changed([t.key], quiet: true);
      } else if (!await _lookFor(f)) {
        return;
      }
    }
    if (!stop.stopped) await covers.keep(_titles.keys);
  }

  @visibleForTesting
  static var fillAtOnce = 2000;

  static String _rel(LinkedFolder f, String path) => p.relative(path, from: f.path);

  /// Why [path] can't be read in place; null when it can.
  String? refusal(String path) {
    final own = _library.root();
    if (p.equals(path, own) || p.isWithin(own, path)) return tr('That folder is in the library already');
    if (p.isWithin(path, own)) return tr("Hon's library is in that folder. Choose one beside it");
    if (folders.any((f) => p.isWithin(f.path, path))) return tr('Hon already reads that folder');
    if (folders.any((f) => p.isWithin(path, f.path))) return tr('Hon already reads a folder inside that one');
    return null;
  }

  /// The folder read at [path] already.
  LinkedFolder? at(String path) => folders.where((f) => p.equals(f.path, path)).firstOrNull;

  /// Reads [path] in place from now on.
  Future<LinkedFolder> add(String path, List<String> categories) async {
    if (at(path) case final f?) {
      await _stopCheck(f);
      f.categories = categories;
      await _db.writeNow([('UPDATE linked_folders SET categories = ? WHERE id = ?', [jsonEncode(categories), f.id])]);
      return f;
    }
    final id = folders.fold(0, (n, f) => f.id > n ? f.id : n) + 1;
    final f = LinkedFolder(id, path, categories)..there = true;
    folders.add(f);
    await _db.writeNow([('INSERT INTO linked_folders (id, path, categories) VALUES (?, ?, ?)', [id, path, jsonEncode(categories)])]);
    notifyListeners();
    return f;
  }

  /// Takes what a search [found] in [f] into the library, as [choose] says.
  Future<LinkedIntake> intake(LinkedFolder f, Choice Function(LocalWork w) choose) async => LinkedIntake._(_Into(this, f, const {}, choose: choose));

  /// [f] is at [path] now.
  Future<void> moved(LinkedFolder f, String path) async {
    if (!p.equals(path, f.path)) {
      if (refusal(path) case final why?) throw UnusableLink(why);
      if (at(path) != null) throw UnusableLink(tr('Hon already reads that folder'));
    }
    final some = [for (final t in _titles.values.where((t) => t.folder == f && !t.lost).take(200)) p.join(path, t.first)];
    if (some.isNotEmpty && !await _anyAway(some)) throw UnusableLink(tr('None of its titles are in that folder'));
    await _stopCheck(f);
    f
      ..path = path
      ..there = null;
    await _db.writeNow([('UPDATE linked_folders SET path = ? WHERE id = ?', [path, f.id])]);
    _show();
    changed([f.id]);
    await check(f);
  }

  /// Stops reading [f]: its titles leave the library, its files stay.
  Future<void> forget(LinkedFolder f) async {
    await _stopCheck(f);
    final keys = [for (final t in _titles.values) if (t.folder == f) t.key];
    folders.remove(f);
    keys.forEach(_titles.remove);
    _splits.removeWhere((s) => s.$1 == f.id);
    _show();
    for (final k in keys) {
      if (!_library.byKey.containsKey(k)) _shelf.remove(k);
    }
    await _db.writeNow([('DELETE FROM linked_titles WHERE folder = ?', [f.id]), ('DELETE FROM linked_folders WHERE id = ?', [f.id])]);
    await _index?.dropLinked(f.id, keys);
    notifyListeners();
  }

  void _save(Iterable<_Title> titles) => unawaited(_db.writeNow([for (final t in titles) _row(t)]).then((_) {}, onError: (Object _) {}));

  static Op _row(_Title t) => (
        'INSERT OR REPLACE INTO linked_titles (folder, place, key, kind, path, first, print, art, added, told, lost) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [t.folder.id, t.place, t.key, t.kind.name, t.path, t.first, t.print, t.art, t.added.microsecondsSinceEpoch, t.told ? 1 : 0, t.lost ? 1 : 0],
      );

  Future<void> close() async {
    _shelf.removeListener(_show);
    _readingFor?.stop();
    for (final f in [...folders]) {
      await _stopCheck(f);
    }
  }
}

/// A search's titles on their way into the library.
class LinkedIntake {
  LinkedIntake._(this._into);
  final _Into _into;
  Future<void> take(Branch b) => _into.take(b);

  /// Everything was found.
  Future<void> end() => _into.end();

  /// It was stopped: what's in stays.
  Future<void> stopped() => _into.flush();
}

/// What a walk through a folder finds, compared with what was known of it.
class _Into {
  _Into(this.of, this.folder, this.was, {this.choose}) : unseen = {for (final t in of._titles.values) if (t.folder == folder) t.place: t};
  final LinkedFolders of;
  final LinkedFolder folder;
  final Map<String, (String, List<String>)> was;
  final Choice Function(LocalWork w)? choose;

  /// Known titles not come across yet, by place.
  final Map<String, _Title> unseen;
  final _unread = <String>[];

  // New ones that may be a known title somewhere else: told once all were looked at.
  final _maybe = <(String, LocalWork)>[];

  final _dirs = <String, (String, List<String>)>{};
  final _parts = <String, List<LinkedPart>>{};
  final _rows = <Op>[];
  final _new = <(Gallery, bool)>[];
  final _since = Stopwatch()..start();

  static String _place(LocalWork w, LinkedFolder f) {
    String rel(String path) => LinkedFolders._rel(f, path);
    if (!w.series) return rel(w.parts.single.path);
    return w.folder != null ? rel(w.folder!) : '${rel(p.dirname(w.parts.first.path))}|${w.title.toLowerCase()}';
  }

  // A chapter's own size tells series with the same chapter names apart.
  static String _print(LocalWork w) => w.series
      ? sha1.convert(utf8.encode([for (final x in w.parts) x.name, '${w.parts.first.bytes}'].join('\n'))).toString()
      : '${w.parts.single.bytes} ${w.parts.single.pages}';

  Future<void> take(Branch b) async {
    final dir = LinkedFolders._rel(folder, b.path);
    _unread.addAll([for (final x in b.unread) LinkedFolders._rel(folder, x)]);
    if (b.same) {
      for (final place in was[dir]!.$2) {
        final t = unseen.remove(place);
        if (t != null && t.lost) _found(t);
      }
      return;
    }
    final places = <String>[];
    for (final w in b.works) {
      final place = _place(w, folder);
      if (w.series && (of._splits.contains((folder.id, place)) || (choose?.call(w).split ?? false))) {
        if (of._splits.add((folder.id, place))) {
          _rows.add((
            'INSERT OR REPLACE INTO linked_titles (folder, place, key, kind, path, first, added) VALUES (?, ?, ?, ?, ?, ?, 0)',
            [folder.id, place, '', _Kind.split.name, place, ''],
          ));
        }
        for (final x in w.parts) {
          final one = LocalWork.single(x);
          places.add(_place(one, folder));
          await _one(places.last, one);
        }
        continue;
      }
      places.add(place);
      await _one(place, w);
    }
    if (b.digest.isNotEmpty) _dirs[dir] = (b.digest, places);
    if (_since.elapsedMilliseconds > 500 || _parts.length > 200) await flush();
  }

  Future<void> _one(String place, LocalWork w) async {
    final t = unseen.remove(place);
    if (t != null && t.series == w.series) return _known(t, w);
    if (choose == null && unseen.values.any((t) => _alike(t, w))) {
      _maybe.add((place, w));
      return;
    }
    _add(place, w);
  }

  bool _alike(_Title t, LocalWork w) => t.series == w.series && (t.print == _print(w) || t.first == LinkedFolders._rel(folder, w.parts.first.path));

  void _found(_Title t) {
    t.lost = false;
    _rows.add(LinkedFolders._row(t));
    of._tell([t.key]);
  }

  Future<void> _known(_Title t, LocalWork w) async {
    final print = _print(w), first = LinkedFolders._rel(folder, w.parts.first.path), before = (t.print, t.first, t.lost, t.path, t.told, t.art);
    if (first != t.first || _art(w) != t.art) await of._covers?.drop(t.key);
    t
      ..print = print
      ..first = first
      ..art = _art(w)
      ..path = _path(w)
      ..lost = false;
    if (t.series) {
      final had = {for (final x in await of._index!.linkedParts(t.key)) x.path: x};
      // What was read before holds until the file changes, which is looked at when it's opened.
      final parts = [for (final x in LinkedFolders._parts(w, folder)) switch (had[x.path]) { final old? when old.stamp.isNotEmpty => old, _ => x }];
      _parts[t.key] = parts;
      if (w.hon == null) {
        await of._list(t, parts);
      } else if (parts.any((x) => x.stamp.isEmpty)) {
        t.told = false;
      }
    }
    if (before != (t.print, t.first, t.lost, t.path, t.told, t.art)) {
      _rows.add(LinkedFolders._row(t));
      of._tell([t.key]);
    }
    // Taken out before, and chosen now.
    if (choose?.call(w).on ?? false) {
      if (!_shelf.entries.containsKey(t.key)) _new.add((_details(w, t.key.substring(t.key.indexOf(':') + 1), choose!(w).title, told: t.told), true));
    }
    // Its new chapters are read in when it's opened again.
    if (of._open.remove(t.key) != null) await flush().then((_) => of.open(t.key));
  }

  String _art(LocalWork w) => w.art == null ? '' : LinkedFolders._rel(folder, w.art!);
  String _path(LocalWork w) => LinkedFolders._rel(folder, w.series ? w.folder ?? p.dirname(w.parts.first.path) : w.parts.single.path);

  void _add(String place, LocalWork w) {
    final part = w.parts.first, chosen = choose?.call(w), g = _details(w, _id(place), chosen?.title ?? w.title, told: w.told);
    // The library, or another folder, has it already.
    if (of._titles.containsKey(g.seriesKey) || _library.byKey.containsKey(g.seriesKey)) return;
    final t = _Title(folder, place, g.seriesKey, w.series ? _Kind.series : part.folder ? _Kind.folder : _Kind.archive,
        path: _path(w), first: LinkedFolders._rel(folder, part.path), print: _print(w), art: _art(w), added: DateTime.now(), told: w.told);
    of._titles[t.key] = t;
    _rows.add(LinkedFolders._row(t));
    if (w.series) _parts[t.key] = LinkedFolders._parts(w, folder);
    _new.add((g, chosen?.on ?? true));
  }

  static Gallery _details(LocalWork w, String id, String title, {required bool told}) {
    final g = w.hon ?? (w.series ? null : w.parts.single.hon) ?? LocalImport.described(w, title, id: id);
    // Chapters whose real ids aren't known would leave their reading behind.
    return w.series ? (Gallery.fromJson(g.toJson())..chapters = told ? [...w.chapters] : []) : g;
  }

  Library get _library => of._library;

  /// The same for the same place, so a folder added again finds its reading.
  String _id(String place) {
    String id(String of) => sha1.convert(utf8.encode(of)).toString().substring(0, 12);
    final one = id(place);
    return of._titles.containsKey('local:$one') ? id('${folder.path}\n$place') : one;
  }

  Future<void> flush() async {
    _since.reset();
    final rows = [..._rows], add = [for (final (g, on) in _new) if (on) g];
    final parts = {..._parts}, dirs = {..._dirs};
    _rows.clear();
    _new.clear();
    _parts.clear();
    _dirs.clear();
    // Before what says they were found: found and not in the library is one the user took out.
    if (add.isNotEmpty) _shelf.addAll(add, categories: folder.categories);
    if (rows.isNotEmpty) await of._db.writeNow(rows);
    // Last: a digest says its titles are in.
    await of._index!.saveLinked(folder.id, dirs: dirs, parts: parts);
    of._tell([folder.id]);
  }

  Shelf get _shelf => of._shelf;

  Future<void> end() async {
    final there = await of._lookFor(folder);
    bool sure(_Title t) => there && !_unread.any((d) => d == '.' || t.path == d || p.isWithin(d, t.path) || p.isWithin(d, t.first));
    for (final (place, w) in _maybe) {
      final same = [for (final t in unseen.values) if (_alike(t, w)) t];
      if (same.length != 1 || !sure(same.single)) {
        _add(place, w);
        continue;
      }
      final t = same.single;
      unseen.remove(t.place);
      _rows.add(('DELETE FROM linked_titles WHERE folder = ? AND place = ?', [folder.id, t.place]));
      t.place = place;
      await _known(t, w);
      _rows.add(LinkedFolders._row(t));
    }
    for (final t in unseen.values) {
      if (t.lost || !sure(t)) continue;
      t.lost = true;
      _rows.add(LinkedFolders._row(t));
      of._tell([t.key]);
    }
    await flush();
    of._show();
  }
}

typedef _TitleRow = (int, String, String, String, String, String, String, String, int, int, int);

(List<(int, String, List<String>)>, List<_TitleRow>) _load(Database db, Object? _) => (
      [
        for (final r in db.select('SELECT id, path, categories FROM linked_folders ORDER BY id'))
          (r['id'] as int, r['path'] as String, [if (r['categories'] case final String c when c.isNotEmpty) for (final x in jsonDecode(c) as List) '$x']),
      ],
      [
        for (final r in db.select('SELECT folder, place, key, kind, path, first, print, art, added, told, lost FROM linked_titles'))
          (r['folder'] as int, r['place'] as String, r['key'] as String, r['kind'] as String, r['path'] as String, r['first'] as String, r['print'] as String, r['art'] as String, r['added'] as int, r['told'] as int, r['lost'] as int),
      ],
    );

/// An empty one that [had] titles is where a drive would be.
Future<bool> _thereAway(String path, bool had) => Isolate.run(() {
      try {
        final d = Directory(path);
        return had ? d.listSync(followLinks: false).isNotEmpty : d.existsSync();
      } on FileSystemException {
        return false;
      }
    });

Future<bool> _anyAway(List<String> paths) => Isolate.run(() => paths.any((x) => FileSystemEntity.typeSync(x) != FileSystemEntityType.notFound));

Future<List<LinkedPart?>> _readAway(String root, List<LinkedPart> parts) => Isolate.run(() => [for (final x in parts) _read(root, x)]);

/// [x] as its file is now, or null for the same as before or one that can't be read.
LinkedPart? _read(String root, LinkedPart x) {
  final path = p.join(root, x.path);
  try {
    final stat = FileStat.statSync(path);
    if (stat.type == FileSystemEntityType.notFound) return null;
    final stamp = '${stat.modified.microsecondsSinceEpoch}:${stat.size}';
    if (x.stamp == stamp) return null;
    final part = x.folder ? readFolderPart(path) : readArchivePart(path);
    // One that's damaged says so when it's read.
    if (part == null) return LinkedPart(x.name, x.path, folder: x.folder, stamp: stamp);
    return LinkedPart(x.name, x.path, folder: x.folder, pages: part.pages, stamp: stamp, about: _about(part));
  } on FileSystemException {
    return null;
  }
}

String _about(LocalPart x) {
  if (x.hon case final own? when own.chapter.isNotEmpty) return jsonEncode({'hon': own.asChapter.toJson()});
  final c = x.comic;
  if (c == null) return '';
  return jsonEncode({
    'comic': {'title': c.title, 'language': c.language, 'number': ?c.number, 'date': ?c.date?.toIso8601String()},
  });
}
