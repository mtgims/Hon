import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import '../sources/source.dart';
import 'chapter_filter.dart';
import 'change.dart';
import 'db.dart';
import 'disk.dart';
import 'doubt.dart';
import 'history.dart' show ReadingWriter;
import 'hon_db.dart';
import 'library.dart';
import 'mihon_backup.dart' show mihonPrefix;
import 'models.dart';
import 'telemetry.dart';
import 'work.dart';
import 'l10n.dart';

/// Site favorites a category pulls in, once or on every start ([keep]).
class ShelfImport {
  final String source, folder;
  bool keep;
  ShelfImport(this.source, {this.folder = '', this.keep = false});

  Map<String, dynamic> toJson() => {'source': source, if (folder.isNotEmpty) 'folder': folder, if (keep) 'keep': true};

  static ShelfImport? fromJson(Object? j) => j is Map && j['source'] is String
      ? ShelfImport(j['source'] as String, folder: j['folder'] is String ? j['folder'] as String : '', keep: j['keep'] == true)
      : null;
}

class ShelfCategory {
  final String id;
  String _name;

  /// All and Saved are Hon's, so they show in the user's language.
  String get name => switch (id) { Shelf.allId => tr('All'), Shelf.savedId => tr('Saved', const {}, 'downloads'), _ => _name };
  set name(String v) => _name = v;

  /// `added`, `read`, `title`, `artist` or `unread`.
  String sort;

  /// A `grid.layout` value, or empty for the app's.
  String display;

  /// `unread`, `downloaded`, `source` or `language`, to their values.
  Map<String, Object?> filter;

  List<ShelfImport> imports;

  /// Check its series for new chapters, and download them with [autoDownload].
  bool check, autoDownload;

  ShelfCategory(this.id, String name,
      {this.sort = 'added', this.display = '', Map<String, Object?>? filter, List<ShelfImport>? imports, this.check = true, this.autoDownload = false})
      : _name = name,
        filter = filter ?? {},
        imports = imports ?? [];

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': _name,
        if (sort != 'added') 'sort': sort,
        if (display.isNotEmpty) 'display': display,
        if (filter.isNotEmpty) 'filter': filter,
        if (imports.isNotEmpty) 'imports': [for (final i in imports) i.toJson()],
        if (!check) 'check': false,
        if (autoDownload) 'autoDownload': true,
      };

  static ShelfCategory? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['name'] is! String) return null;
    return ShelfCategory(j['id'] as String, j['name'] as String,
        sort: j['sort'] is String ? j['sort'] as String : 'added',
        display: j['display'] is String ? j['display'] as String : '',
        filter: j['filter'] is Map ? (j['filter'] as Map).cast<String, Object?>() : null,
        imports: [for (final i in j['imports'] is List ? j['imports'] as List : const []) ?ShelfImport.fromJson(i)],
        check: j['check'] != false,
        autoDownload: j['autoDownload'] == true);
  }
}

class ShelfUpdate {
  final String key; // the series'
  final Chapter chapter;
  final DateTime at;
  const ShelfUpdate(this.key, this.chapter, this.at);

  Map<String, dynamic> toJson() => {'key': key, 'chapter': chapter.toJson(), 'at': at.toIso8601String()};

  static ShelfUpdate? fromJson(Object? j) {
    if (j is! Map || j['key'] is! String) return null;
    final c = Chapter.fromJson(j['chapter']), at = DateTime.tryParse('${j['at']}');
    return c == null || at == null ? null : ShelfUpdate(j['key'] as String, c, at);
  }
}

/// A title in the library: enough to show it and, for a series, the chapters its source
/// listed when it was last opened.
class ShelfEntry {
  Gallery gallery;
  final DateTime added;
  List<String> categories;

  /// When its source was last asked for news of it and answered (ms since epoch).
  int? checked;
  ShelfEntry(this.gallery, this.added, {List<String>? categories, this.checked}) : categories = categories ?? [];

  String get key => gallery.seriesKey;

  Map<String, dynamic> toJson() => {
        'gallery': gallery.toJson(),
        'added': added.toIso8601String(),
        if (categories.isNotEmpty) 'categories': categories,
        'checked': ?checked,
      };

  static ShelfEntry? fromJson(Object? j) {
    if (j is! Map || j['gallery'] is! Map) return null;
    final g = Gallery.fromJson((j['gallery'] as Map).cast<String, dynamic>());
    if (g.id.isEmpty) return null;
    return ShelfEntry(g, DateTime.tryParse('${j['added']}') ?? DateTime(2000),
        categories: [for (final c in j['categories'] is List ? j['categories'] as List : const []) if (c is String) c],
        checked: (j['checked'] as num?)?.toInt());
  }
}

/// A title [Shelf.replace] put another in the place of: what was at both keys.
typedef Replaced = ({String from, String to, ShelfEntry old, ShelfEntry? there, bool wasLeftOut, bool toLeftOut});

/// In the library, saved on disk, or both.
class LibraryTitle {
  final String key;
  final ShelfEntry? entry;
  final LibraryItem? item;
  const LibraryTitle(this.key, {this.entry, this.item});

  Gallery get gallery => entry?.gallery ?? item!.gallery;
  bool get downloaded => item != null;
  DateTime get added => entry?.added ?? item!.added;
  List<String> get categories => entry?.categories ?? const [];
}

/// A title whose source failed the last check, since when, and the error's [SourceException.code].
/// Not [asked]: its source had failed too many before it.
typedef Unchecked = ({DateTime since, String code, bool asked});

/// The user's own list of titles, separate from site accounts and downloads, kept in hon.db.
/// Titles are in memory without their chapter lists: [chaptersOf] reads one. Its parts are
/// category ids (their own settings), [categorySettings] and [checkProgress].
class Shelf extends ChangeNotifier with Store {
  static const version = 1;

  final Db db;

  /// Told when a title's cover has another address.
  void Function(String from, String to)? onCover;

  /// The chapters of a title saved on disk, by id.
  Set<String> Function(String key) savedIn = (_) => const {};

  /// What the user reads of a title's chapters; [refilter] once it changes.
  ChapterFilter Function(String key) filterOf = (_) => const ChapterFilter();

  /// Told when the readings of a title went along to its chapters' new ids.
  Future<void> Function(String key)? onRelisted;

  /// The language most titles of the library are in; empty when none says.
  String get usualLanguage {
    if (_usual case (final at, final language) when at == generation) return language;
    final titles = <String, int>{};
    for (final e in entries.values) {
      if (e.gallery.language case final l when l.isNotEmpty) titles.update(l, (n) => n + 1, ifAbsent: () => 1);
    }
    final most = titles.entries.fold<MapEntry<String, int>?>(null, (a, b) => a == null || b.value > a.value ? b : a)?.key ?? '';
    _usual = (generation, most);
    return most;
  }

  (int, String)? _usual;

  /// library.json from before hon.db: brought in the first time, and again when an older Hon
  /// has written it since. Never written.
  final String? json;

  Shelf({Db? db, this.json}) : db = db ?? Db.memory(honSchema) {
    this.db.addWriter(_delta);
    _base = _head();
  }

  List<ShelfCategory> categories = [];
  Map<String, ShelfEntry> entries = {};

  /// Its sort, filter and layout are kept like a category's.
  ShelfCategory all = ShelfCategory(allId, 'All');
  static const allId = 'all';

  /// Downloads › Saved: everything on disk, in the library or not.
  ShelfCategory saved = ShelfCategory(savedId, 'Saved');
  static const savedId = 'saved';

  /// Newest first.
  List<ShelfUpdate> updates = [];
  static const maxUpdates = 2000;

  // The listed chapters with the numbers of [updates], by series: only where a number has several.
  Map<String, List<Chapter>> _copies = {};

  /// The other copies of [u]'s chapter that the user reads as one with it.
  List<Chapter> otherCopiesOf(ShelfUpdate u) => (_others ??= _otherCopies())[u] ?? const [];

  // Kept until something changes: Updates asks for every row each time it's drawn.
  Map<ShelfUpdate, List<Chapter>>? _others;

  Map<ShelfUpdate, List<Chapter>> _otherCopies() {
    final byTitle = {
      for (final MapEntry(:key, value: listed) in _copies.entries)
        if (copiesByNumber(listed, filterOf(key)) case final m when m.isNotEmpty) key: m,
    };
    return HashMap.identity()
      ..addAll({
        for (final u in updates)
          if (byTitle[u.key]?[u.chapter.number] case final l?) u: [for (final c in l) if (c.id != u.chapter.id) c],
      });
  }

  /// Last check, and last time Updates was opened.
  DateTime? lastCheck, lastSeen;

  /// No source answered the last check, so it doesn't count.
  bool unanswered = false;

  /// The check of the library at the start got no answer, and is still to do.
  bool get owed => _owed;
  bool _owed = false;

  final _unchecked = <String, Unchecked>{};
  var _uncheckedDirty = false;

  /// The checked titles whose source didn't answer for them, by key.
  Map<String, Unchecked> get unchecked => {
        for (final MapEntry(:key, :value) in _unchecked.entries)
          if (entries[key] case final e? when e.gallery.isSeries && checks(e)) key: value,
      };

  /// Failures in a row after which a source is left for the next check.
  static const failuresInARow = 3;

  /// When the running or last check started.
  DateTime? checkStarted;

  /// Downloaded series removed from the library with their files kept, so checks don't re-add them.
  Set<String> leftOut = {};

  /// Titles and chapters whose files the user deleted, from sources with favorites, so the download
  /// of new favorites at the start leaves them alone.
  Set<String> deleted = {};

  void noteDeleted(Iterable<String> keys) {
    final known = deleted.length;
    deleted.addAll(keys);
    if (deleted.length != known) _save();
  }

  /// The user asked for [key] again.
  void wanted(String key) {
    if (deleted.remove(key)) _save();
  }

  /// Titles brought in from another app that Migrate library moved since: from its key to the next,
  /// so bringing them in again finds them.
  final _movedTo = <String, String>{};

  /// Where the imported title [key] is now: [key] itself unless it was moved to another source.
  String whereNow(String key) {
    final been = <String>{};
    while (been.add(key)) {
      key = _movedTo[key] ?? key;
    }
    return key;
  }

  /// For auto-download: [fresh] is what [newChapters] says.
  void Function(ShelfEntry e, List<Chapter> fresh)? onNewChapters;

  /// Downloads that left the library when it stopped listing everything on disk. Shown to the user
  /// once, then 0.
  int get movedDownloads => _moved;
  set movedDownloads(int n) {
    _moved = n;
    notifyListeners();
  }

  int _moved = 0;

  /// Progress of a running check, apart from the shelf: every card listens to the shelf, and
  /// a check of a big library moves on hundreds of times.
  Part get checkProgress => part(_checkPart);
  ({int done, int total})? get checking => _checking;
  ({int done, int total})? _checking;
  static const _checkPart = 'check';

  set _progress(({int done, int total})? p) {
    if (p == _checking) return;
    _checking = p;
    changed(const [_checkPart], quiet: true);
  }
  Stop? _check;

  /// Whether library.json is to be brought in first ([bringIn]).
  Future<bool> toBringIn() async {
    final (mark, had) = await _mark();
    return mark != null && mark != had;
  }

  Future<(String?, String?)> _mark() async {
    final path = json;
    if (path == null || db.unreadable != null) return (null, null);
    final f = File(path);
    if (!await f.exists()) return (null, null);
    final stat = await f.stat();
    try {
      return ('${stat.modified.microsecondsSinceEpoch}:${stat.size}', await db.read(readMeta, 'library.json'));
    } on Object {
      return (null, null);
    }
  }

  /// Brings library.json in when [toBringIn]: what it has joins what hon.db has (its details,
  /// categories and chapter lists win, titles only hon.db has stay).
  Future<void> bringIn({bool again = false}) async {
    final (mark, had) = await _mark();
    if (mark == null || (mark == had && !again)) return;
    await Telemetry.span('library.import', () => db.change(_importLibrary, (json!, mark)));
  }

  Future<void> load() async {
    await bringIn();
    await reload();
  }

  /// Reads the library from hon.db. Changes made meanwhile and not yet written stay.
  Future<void> reload() async {
    final pending = {for (final k in _dirty) k: entries[k]};
    try {
      final (j, list, ups, unchecked, copies) = await _readAll();
      _copies = copies;
      if (!_uncheckedDirty) {
        _unchecked
          ..clear()
          ..addAll(unchecked);
      }
      // What was changed here meanwhile goes over what hon.db has; the rest is hon.db's, which
      // may have just come from library.json.
      final mine = _head(), head = _replaced ? mine : mergeHead(_base, mine, j);
      _read(head, list, ups);
      _base = _head();
      _headDirty = _headDirty || jsonEncode(head) != jsonEncode(j);
      _loaded = true;
      _replaced = false;
    } on StateError {
      // hon.db couldn't be opened: the library starts empty, and says so (Db.unreadable).
      return;
    }
    for (final MapEntry(:key, :value) in pending.entries) {
      if (value == null) {
        entries.remove(key);
      } else {
        entries[key] = value;
      }
    }
    unawaited(db.change(_tidy, null).then((_) {}, onError: (Object _) {}));
    unawaited(_dropExtras());
    notifyListeners();
  }

  /// Takes out what checks recorded before they went by [newChapters]: once, and again after such a
  /// list is brought in.
  Future<void> _dropExtras() async {
    try {
      final dropped = await db.change(_withoutExtras, {for (final u in updates) u.key: (filterOf(u.key), savedIn(u.key))});
      if (dropped.isEmpty) return;
      updates.removeWhere((u) => dropped[u.key]?.contains(u.chapter.id) ?? false);
      notifyListeners();
    } on Object {
      // Left for the next start.
    }
  }

  /// [f] writes the library where the database is, given its header as it is now, and what's here
  /// follows. [f] is a top-level function.
  Future<R> changeThere<A, R>(R Function(Database db, (Map<String, dynamic> head, A) arg) f, A arg) async {
    stopCheck();
    await db.flush();
    final head = _base = _head(), before = [...entries.keys];
    _held = true;
    try {
      final r = await db.change(f, (head, arg));
      await reload();
      for (final k in {...before, ...entries.keys}) {
        _chaptersChanged(k);
      }
      return r;
    } finally {
      _held = false;
      if (_dirty.isNotEmpty || _headDirty) db.schedule();
      notifyListeners();
    }
  }

  /// [change] writes some titles or the header where the database is, and says which titles
  /// ([titlesOf]); only those are read again. What changes here meanwhile goes over them.
  Future<R> followThere<R>(Future<R> Function() change, Set<String> Function(R) titlesOf) async {
    await db.flush();
    _base = _head();
    _held = true;
    try {
      final r = await change(), keys = titlesOf(r);
      final (head, titles) = await db.read(_headAndTitles, [...keys]);
      final next = mergeHead(_base, _head(), head);
      _read(next, null, null);
      _base = _head();
      final now = {for (final e in titles) e.key: e}, known = {for (final c in categories) c.id};
      for (final k in keys.difference(_dirty)) {
        if (now[k] case final e?) {
          // A running check holds the titles it asks for.
          (entries[k] ??= e).categories = e.categories;
        } else {
          entries.remove(k);
        }
      }
      for (final e in entries.values) {
        if (!e.categories.every(known.contains)) e.categories = [...e.categories.where(known.contains)];
      }
      return r;
    } finally {
      _held = false;
      if (_dirty.isNotEmpty || _headDirty) db.schedule();
      notifyListeners();
    }
  }

  Future<(Map?, List<ShelfEntry>, List<ShelfUpdate>, Map<String, Unchecked>, Map<String, List<Chapter>>)> _readAll() async {
    try {
      return await Telemetry.span('library.load', () => db.read(_loadLibrary, maxUpdates));
    } on DbDamaged {
      await db.recover();
      await bringIn(again: true);
      return await db.read(_loadLibrary, maxUpdates);
    }
  }

  void _read(Map? j, List<ShelfEntry>? list, List<ShelfUpdate>? ups) {
    if (j != null) {
      categories = [
        for (final c in j['categories'] is List ? j['categories'] as List : const [])
          if (ShelfCategory.fromJson(c) case final x? when x.id != allId && x.id != savedId) x,
      ];
      all = ShelfCategory.fromJson(j['all']) ?? ShelfCategory(allId, 'All');
      saved = ShelfCategory.fromJson(j['saved']) ?? ShelfCategory(savedId, 'Saved');
      lastCheck = DateTime.tryParse('${j['lastCheck']}');
      lastSeen = DateTime.tryParse('${j['lastSeen']}');
      Set<String> keys(Object? l) => {for (final k in l is List ? l : const []) if (k is String) k};
      leftOut = keys(j['leftOut']);
      deleted = keys(j['deleted']);
      _movedTo
        ..clear()
        ..addAll({for (final MapEntry(:key, :value) in (j['movedTo'] is Map ? j['movedTo'] as Map : const {}).entries) '$key': '$value'});
    }
    if (ups != null) updates = ups;
    if (list == null) return;
    final known = {for (final c in categories) c.id};
    entries = {};
    for (final x in list) {
      x.categories.removeWhere((c) => !known.contains(c));
      entries[x.key] = x;
    }
  }

  /// The whole library as an export file has it, chapter lists included.
  Future<Map<String, dynamic>> exportJson() async {
    await db.flush().then((_) {}, onError: (Object _) {});
    final lists = await db.read(_allChapters, null);
    return {
      ..._head(),
      if (updates.isNotEmpty) 'updates': [for (final u in updates) u.toJson()],
      'entries': [
        for (final e in entries.values)
          {...e.toJson(), 'gallery': {...e.gallery.toJson(), if (lists[e.key] case final l? when l.isNotEmpty) 'chapters': [for (final c in l) c.toJson()]}},
      ],
    };
  }

  /// [seriesKey]'s chapters as its site last listed them; empty when the library doesn't have it
  /// or they were never listed.
  Future<List<Chapter>> chaptersOf(String seriesKey) async {
    if (_chapters[seriesKey] case final l?) return l;
    if (!entries.containsKey(seriesKey)) return const [];
    try {
      return await db.read(_chapterList, seriesKey);
    } on Object {
      return const [];
    }
  }

  /// [g] with the chapters the library keeps for it, when it came without (a library card).
  Future<Gallery> withStoredChapters(Gallery g) async {
    if (!g.isSeries || g.chapter.isNotEmpty || g.chapters.isNotEmpty) return g;
    final l = await chaptersOf(g.seriesKey);
    if (l.isEmpty) return g;
    return Gallery.fromJson(g.toJson())..chapters = l;
  }

  /// How often a title's chapter list changed this run, by series: a summary of it is good while
  /// this stays the same.
  int chaptersVersion(String seriesKey) => _chaptersVersion[seriesKey] ?? 0;
  final _chaptersVersion = <String, int>{};

  void _chaptersChanged(String key) => _chaptersVersion[key] = chaptersVersion(key) + 1;

  // What's still to be written.
  final _dirty = <String>{};
  // Titles that went since the last write, also ones added again since: whoever goes by hon.db's
  // deletes (`sync.dart`) hears that they went.
  final _went = <String>{};
  final _chapters = <String, List<Chapter>>{};
  final _newUpdates = <ShelfUpdate>[];
  var _headDirty = false, _wipe = false;
  // The header as hon.db had it when last read, and whether it was: until then this run's
  // header is only what changed, and writing it whole would drop what hon.db has.
  late Map<String, dynamic> _base;
  var _loaded = false;
  // An import replaced the library: this run's header is all of it.
  var _replaced = false;

  // While [changeThere] writes the library: what's here is of the one before it.
  var _held = false;

  List<Op> _delta() {
    final ops = <Op>[];
    if (_held) return ops;
    if (_wipe) {
      ops.addAll([('DELETE FROM titles', const []), ('DELETE FROM chapters', const []), ('DELETE FROM updates', const []), (staleAll, const [])]);
      _dirty.addAll(entries.keys);
      _newUpdates
        ..clear()
        ..addAll(updates.reversed);
      _headDirty = true;
      _wipe = false;
    }
    for (final k in _dirty) {
      final e = entries[k];
      if (e == null || _went.contains(k)) ops.add(('DELETE FROM titles WHERE key = ?', [k]));
      if (e != null) ops.add((_upsertTitle, [k, e.added.microsecondsSinceEpoch, e.categories.isEmpty ? '' : jsonEncode(e.categories), e.checked, encodedGallery(e.gallery)]));
    }
    _dirty.clear();
    _went.clear();
    for (final MapEntry(:key, :value) in _chapters.entries) {
      ops.addAll(chapterOps(key, value));
    }
    _chapters.clear();
    if (_uncheckedDirty) {
      ops.add(('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', [
        'library.unchecked',
        jsonEncode({for (final MapEntry(:key, :value) in unchecked.entries) key: [value.since.millisecondsSinceEpoch, value.code, if (value.asked) 1]}),
      ]));
      _uncheckedDirty = false;
    }
    if (_headDirty && (_loaded || _replaced)) {
      ops.add(('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', ['library', jsonEncode(_head())]));
      _headDirty = false;
    }
    if (_newUpdates.isNotEmpty) {
      for (final u in _newUpdates) {
        ops.add(('INSERT INTO updates (series, chapter, at) VALUES (?, ?, ?)', [u.key, jsonEncode(u.chapter.toJson()), u.at.microsecondsSinceEpoch]));
      }
      ops.add(('DELETE FROM updates WHERE rowid NOT IN (SELECT rowid FROM updates ORDER BY rowid DESC LIMIT $maxUpdates)', const []));
      _newUpdates.clear();
    }
    return ops;
  }

  /// What the library keeps of itself, beside its titles.
  Map<String, dynamic> get header => _head();

  Map<String, dynamic> _head() => {
        'version': version,
        'all': all.toJson(),
        'saved': saved.toJson(),
        'categories': [for (final c in categories) c.toJson()],
        if (lastCheck != null) 'lastCheck': lastCheck!.toIso8601String(),
        if (lastSeen != null) 'lastSeen': lastSeen!.toIso8601String(),
        if (leftOut.isNotEmpty) 'leftOut': leftOut.toList(),
        if (deleted.isNotEmpty) 'deleted': deleted.toList(),
        if (_movedTo.isNotEmpty) 'movedTo': {..._movedTo},
      };

  /// After a change to the library's own settings or to [keys]' titles.
  void _save([Iterable<String> keys = const []]) {
    _dirty.addAll(keys);
    _headDirty = true;
    db.schedule();
    notifyListeners();
  }

  /// A new title, or one's details: its chapter list goes in as given, when it came with one.
  void _put(String key, Gallery g, DateTime added, List<String> categories) {
    entries[key] = ShelfEntry(_details(g), added, categories: categories);
    if (g.chapter.isEmpty && g.chapters.isNotEmpty) {
      _chapters[key] = [...g.chapters];
      _chaptersChanged(key);
    }
    _dirty.add(key);
  }

  bool contains(Gallery g) => entries.containsKey(g.seriesKey);

  /// Whether a title in the library was added as the catalogue title [key].
  bool hasCatalogue(String key) => fromCatalogue(key) != null;

  /// The library's title added as the catalogue title [key].
  Gallery? fromCatalogue(String key) {
    if (_catalogueAt != generation) {
      _catalogueAt = generation;
      _byCatalogue = {for (final e in entries.values) if (e.gallery.catalogue.isNotEmpty) e.gallery.catalogue: e.gallery};
    }
    return _byCatalogue[key];
  }

  var _catalogueAt = -1;
  var _byCatalogue = <String, Gallery>{};
  ShelfEntry? operator [](String seriesKey) => entries[seriesKey];

  /// Adds [g]'s series (or [g]), or moves it to [categories] if it's already in.
  void add(Gallery g, {List<String>? categories}) {
    final e = entries[g.seriesKey];
    leftOut.remove(g.seriesKey);
    if (e != null) {
      if (categories != null) {
        e.categories = _known(categories);
        _save([e.key]);
      }
      unawaited(_absorb(e, g));
      return;
    }
    _put(g.seriesKey, g, DateTime.now(), _known(categories ?? const []));
    _save();
  }

  void addAll(Iterable<Gallery> gs, {List<String>? categories}) {
    final now = DateTime.now();
    for (final g in gs) {
      leftOut.remove(g.seriesKey);
      final e = entries[g.seriesKey];
      if (e == null) {
        _put(g.seriesKey, g, now, _known(categories ?? const []));
      } else if (categories != null) {
        e.categories = {...e.categories, ..._known(categories)}.toList();
        _dirty.add(e.key);
      }
    }
    _save();
  }

  /// [filesKept]: stays on disk, and update checks leave it out.
  ShelfEntry? remove(String seriesKey, {bool filesKept = false}) {
    final e = entries.remove(seriesKey);
    if (e != null) _went.add(seriesKey);
    if (filesKept) leftOut.add(seriesKey);
    if (e != null || filesKept) _save([seriesKey]);
    return e;
  }

  void restore(ShelfEntry e) {
    entries[e.key] = e;
    leftOut.remove(e.key);
    _save([e.key]);
  }

  /// Each `to` takes its `from`'s place (series keys), with its categories and date added; one no
  /// longer in the library is left alone. `filesKept`: the old one's downloads stay on disk and
  /// update checks leave them out. Returns what [undoReplace] puts back.
  List<Replaced> replace(Iterable<({String from, Gallery to, bool filesKept})> titles) {
    final done = <Replaced>[];
    for (final (:from, :to, :filesKept) in titles) {
      final old = entries.remove(from), key = to.seriesKey;
      if (old == null) continue;
      final there = entries[key];
      done.add((from: from, to: key, old: old, there: there, wasLeftOut: leftOut.contains(from), toLeftOut: leftOut.contains(key)));
      if (to.catalogue.isEmpty) to.catalogue = old.gallery.catalogue;
      _put(key, to, old.added, {...?there?.categories, ...old.categories}.toList());
      if (filesKept) leftOut.add(from);
      leftOut.remove(key);
      _movedTo.remove(key);
      if (from.startsWith(mihonPrefix) || _movedTo.containsValue(from)) _movedTo[from] = key;
    }
    if (done.isNotEmpty) _save([for (final r in done) ...[r.from, r.to]]);
    return done;
  }

  void undoReplace(List<Replaced> titles) {
    for (final r in titles.reversed) {
      if (r.there case final t?) {
        entries[r.to] = t;
      } else {
        entries.remove(r.to);
      }
      entries[r.from] = r.old;
      if (!r.wasLeftOut) leftOut.remove(r.from);
      if (r.toLeftOut) leftOut.add(r.to);
      _movedTo.remove(r.from);
    }
    if (titles.isNotEmpty) _save([for (final r in titles) ...[r.from, r.to]]);
  }

  void setCategories(Iterable<String> keys, List<String> ids) {
    final known = _known(ids);
    for (final k in keys) {
      entries[k]?.categories = [...known];
    }
    _save(keys);
  }

  /// Titles written to hon.db from elsewhere ([added]), and those whose chapters were ([longer]).
  void adopt(Iterable<ShelfEntry> added, {Iterable<String> longer = const []}) {
    for (final e in added) {
      entries[e.key] = e;
      if (_movedTo.remove(e.key) != null) _headDirty = true;
      _chaptersChanged(e.key);
    }
    longer.forEach(_chaptersChanged);
    if (_headDirty) db.schedule();
    notifyListeners();
  }

  /// Makes room for titles that come back: their [categories], but for those here by id or name,
  /// and where they [went]. Gives the ids to use for theirs, and what takes it all back.
  ({Map<String, String> ids, void Function() undo}) expect(List<ShelfCategory> categories, Map<String, String> went) {
    final ids = <String, String>{}, made = <ShelfCategory>[];
    for (final c in categories) {
      final here = category(c.id) ?? this.categories.where((x) => x.name.toLowerCase() == c.name.toLowerCase()).firstOrNull;
      if (here == null) {
        this.categories.add(c);
        made.add(c);
      }
      ids[c.id] = (here ?? c).id;
    }
    final before = {for (final k in went.keys) k: _movedTo[k]};
    _movedTo.addAll(went);
    _save();
    return (
      ids: ids,
      undo: () {
        for (final c in made) {
          deleteCategory(c.id);
        }
        for (final MapEntry(:key, :value) in before.entries) {
          value == null ? _movedTo.remove(key) : _movedTo[key] = value;
        }
        _save();
      }
    );
  }

  /// Titles taken out of hon.db there.
  void forget(Iterable<String> keys) {
    final gone = keys.toSet(), known = _movedTo.length;
    _movedTo.removeWhere((_, to) => gone.contains(to));
    if (_movedTo.length != known) _headDirty = true;
    for (final k in keys) {
      entries.remove(k);
      _dirty.remove(k);
      _chapters.remove(k);
      _chaptersChanged(k);
    }
    if (_headDirty) db.schedule();
    notifyListeners();
  }

  /// Takes in what a source just said about a series in the library, unless there's [doubtOf] it.
  /// Without [news], chapters it didn't have aren't told as new ones (the user just imported them).
  /// [sure]: it's right whatever it says, as it comes from the user's files or was looked at before.
  Future<void> refresh(Gallery g, {bool news = true, bool sure = false}) async {
    if (entries[g.seriesKey] case final e?) {
      // A card from a search has no chapter list, which says nothing.
      if (await _absorb(e, g, news: news, sure: sure || g.chapters.isEmpty) == null) return;
      if (_unchecked.remove(e.key) != null) {
        _uncheckedDirty = true;
        _save();
      }
    }
  }

  final _doubts = <String, Doubt>{};

  /// What [seriesKey]'s source said last, when it looked wrong and wasn't taken in.
  Doubt? doubtOf(String seriesKey) => entries.containsKey(seriesKey) ? _doubts[seriesKey] : null;

  /// What to go by once its source has given [answer] for [asked]: that, or when it looks wrong,
  /// the title as the library has it, and [doubtOf] says why.
  Future<Gallery> hear(Gallery asked, Gallery answer) async {
    final e = entries[asked.seriesKey];
    if (e == null) return answer;
    final doubt = await _wrong(e, answer);
    return doubt == null ? answer : (Gallery.fromJson(e.gallery.toJson())..chapters = [...doubt.before]);
  }

  /// The user says what the source gave is right.
  Future<Gallery?> believe(String seriesKey) async {
    final g = _doubts.remove(seriesKey)?.answer, e = entries[seriesKey];
    if (g == null || e == null) return null;
    await refresh(g, sure: true);
    return g;
  }

  Future<Doubt?> _wrong(ShelfEntry e, Gallery g) async {
    if (g.chapter.isNotEmpty || !e.gallery.isSeries) return null;
    Doubt? doubt;
    try {
      final before = _chapters[e.key] ?? await db.read(_beforeLoss, (e.key, g.chapters));
      if (before != null) doubt = Doubt.of(e.gallery, before, g);
    } on Object {
      // Without the list from before there's nothing to compare with.
    }
    if (doubt == null ? _doubts.remove(e.key) != null : identical(entries[e.key], e)) {
      if (doubt != null) _doubts[e.key] = doubt;
      notifyListeners();
    }
    return doubt;
  }

  /// Takes [g]'s details and chapter list into [e] and records its [newChapters]. How many there
  /// were, or null when it looks wrong and nothing was taken in.
  Future<int?> _absorb(ShelfEntry e, Gallery g, {bool news = true, bool sure = false}) async {
    if (g.chapter.isNotEmpty) return 0;
    if (!sure && await _wrong(e, g) != null) return null;
    final next = _details(g, keep: e.gallery);
    if (!_same(next, e.gallery)) {
      if (next.thumb != e.gallery.thumb) onCover?.call(e.gallery.thumb, next.thumb);
      e.gallery = next;
      _save([e.key]);
    }
    if (g.chapters.isEmpty) return 0;
    var fresh = const <Chapter>[];
    try {
      // Where the list is: what's new is worked out there, with the list written.
      final put = await db.change(_putChapters, (e.key, [...g.chapters], savedIn(e.key), filterOf(e.key)));
      if (put == null) return 0;
      if (put.relisted.isNotEmpty) {
        for (final l in [updates, _newUpdates]) {
          for (final (i, u) in l.indexed) {
            if (put.relisted[u.chapter.id] case final to? when u.key == e.key) l[i] = ShelfUpdate(u.key, to, u.at);
          }
        }
        await onRelisted?.call(e.key);
      }
      fresh = put.fresh;
    } on Object {
      _chapters[e.key] = [...g.chapters];
      db.schedule();
    }
    _chaptersChanged(e.key);
    final told = news && identical(entries[e.key], e) ? fresh.length : 0;
    if (told > 0) {
      final now = DateTime.now();
      final found = [for (final c in fresh.reversed) ShelfUpdate(e.key, c, now)];
      updates.insertAll(0, found);
      _newUpdates.addAll(found.reversed);
      if (updates.length > maxUpdates) updates.removeRange(maxUpdates, updates.length);
      _shownUpdates = null;
      onNewChapters?.call(e, fresh);
    }
    final numbers = {for (final u in updates) if (u.key == e.key) ?u.chapter.number};
    final listed = [for (final c in g.chapters) if (numbers.contains(c.number)) c];
    hasCopies(listed, (c) => c) ? _copies[e.key] = listed : _copies.remove(e.key);
    _save();
    return told;
  }

  /// Whether the user's filters hide a title from Updates; [refilter] once they change.
  bool Function(Gallery g) hides = (_) => false;

  void refilter() {
    if (updates.isNotEmpty) notifyListeners();
  }

  /// [updates] through the user's filters, for titles and for each one's chapters.
  List<ShelfUpdate> get shownUpdates => _shownUpdates ??= _throughFilters();
  List<ShelfUpdate>? _shownUpdates;

  List<ShelfUpdate> _throughFilters() {
    final byTitle = <String, List<ShelfUpdate>>{};
    for (final u in updates) {
      (byTitle[u.key] ??= []).add(u);
    }
    final shown = Set<ShelfUpdate>.identity();
    for (final MapEntry(:key, value: found) in byTitle.entries) {
      if (entries[key]?.gallery case final g? when hides(g)) continue;
      shown.addAll(pickChapters(found, filterOf(key).copyWith(read: 'all', saved: 'all'), (u) => u.chapter, isRead: (_) => false, isSaved: (_) => false));
    }
    return List.unmodifiable(updates.where(shown.contains));
  }

  @override
  void notifyListeners() {
    _shownUpdates = _others = null;
    super.notifyListeners();
  }

  /// Chapters found since Updates was last opened.
  int get unseen {
    final since = lastSeen;
    return (since == null ? shownUpdates : shownUpdates.takeWhile((u) => u.at.isAfter(since))).length;
  }

  void markSeen() {
    if (unseen == 0 && lastSeen != null) return;
    lastSeen = DateTime.now();
    _save();
  }

  /// Titles without a category go by All.
  bool checks(ShelfEntry e) => e.categories.isEmpty ? all.check : e.categories.any((id) => category(id)?.check ?? false);

  bool autoDownloads(ShelfEntry e) =>
      e.categories.isEmpty ? all.autoDownload : e.categories.any((id) => category(id)?.autoDownload ?? false);

  /// Asks each source again for the checked series and records new chapters. One source's titles
  /// go one at a time (site limits), sources in parallel. Series in [downloaded] the library
  /// doesn't have yet join All first, unless removed with their files kept.
  /// A source that fails [failuresInARow] titles in a row has its others left for the next check,
  /// which asks those first and the ones that failed last.
  /// [keys]: only these titles.
  /// Returns how many chapters were new, or null if a check was already running.
  /// [parallel] sources at a time: each runs an extension, and all at once is what made search
  /// lag with many installed.
  Future<int?> checkUpdates(Map<String, Source> sources,
      {Iterable<LibraryItem> downloaded = const [], ShelfCategory? only, Set<String>? keys, int parallel = 12}) async {
    if (checking != null) return null;
    _adopt(sources, downloaded);
    final bySource = <Source, List<ShelfEntry>>{}, whole = keys == null && (only == null || only.id == allId);
    for (final e in entries.values) {
      final s = sources[e.gallery.source];
      // A category the user picked: every series in it, even ones not checked on their own.
      final wanted = whole ? checks(e) : keys?.contains(e.key) ?? e.categories.contains(only!.id);
      if (s != null && e.gallery.isSeries && wanted) (bySource[s] ??= []).add(e);
    }
    final total = bySource.values.fold(0, (a, l) => a + l.length);
    var done = 0, found = 0;
    final stop = _check = Stop();
    checkStarted = DateTime.now();
    var answered = total == 0;
    final failed = <String, Unchecked>{}, asked = {for (final l in bySource.values) for (final e in l) e.key};
    void fail(ShelfEntry e, String code, {bool asked = true}) =>
        failed[e.key] = (since: _unchecked[e.key]?.since ?? checkStarted!, code: code, asked: asked);
    _progress = (done: 0, total: total);
    Future<void> run(Source s, List<ShelfEntry> l) async {
      final quiet = await stop.step(_unchanged(s, l, stop));
      if (quiet.ids.isNotEmpty) {
        answered = true;
        for (final e in l) {
          if (quiet.ids.contains(e.key)) e.checked = quiet.at;
        }
        _dirty.addAll(quiet.ids);
        done += quiet.ids.length;
        _progress = (done: done, total: total);
        db.schedule();
      }
      int turn(ShelfEntry e) => switch (_unchecked[e.key]) { null => 1, final u => u.asked ? 2 : 0 };
      final left = [for (final (i, e) in l.indexed) if (!quiet.ids.contains(e.key)) (i, e)]
        ..sort((a, b) => turn(a.$2) == turn(b.$2) ? a.$1 - b.$1 : turn(a.$2) - turn(b.$2));
      var missed = 0;
      for (final (n, (_, e)) in left.indexed) {
        final at = DateTime.now().millisecondsSinceEpoch;
        try {
          final d = await stop.step(s.latest(e.gallery, stop: stop));
          answered = true;
          // Removed from the library while the site answered.
          if (identical(entries[e.key], e)) {
            found += await _absorb(e, d) ?? (throw SourceException(_doubts[e.key]?.says(s.name) ?? '', code: 'doubt'));
            e.checked = at;
            // Nothing a page shows changed with the check time alone.
            _dirty.add(e.key);
            db.schedule();
          }
          missed = 0;
        } on Stopped {
          rethrow;
        } on Exception catch (x) {
          final code = x is SourceException ? x.code ?? '' : '';
          if (x is SourceException && x.siteAnswered) answered = true;
          fail(e, code);
          missed = code == 'notFound' ? 0 : missed + 1;
          if (missed == failuresInARow) {
            for (final (_, e) in left.skip(n + 1)) {
              fail(e, code, asked: false);
            }
            done += left.length - n;
            _progress = (done: done, total: total);
            return;
          }
        }
        done++;
        _progress = (done: done, total: total);
      }
    }

    final pool = Pool(max(parallel, 1));
    try {
      await Future.wait([for (final MapEntry(:key, :value) in bySource.entries) pool.run(() => run(key, value), stop: stop, letGo: key.onCheck)]);
    } on Stopped {
      // stopCheck: the sources still answering were waited for.
    } finally {
      if (!stop.stopped) {
        unanswered = !answered;
        if (whole) _owed = unanswered;
        if (answered && whole) lastCheck = DateTime.now();
        // With no answer at all, it's the connection that's down.
        if (answered) {
          _unchecked
            ..removeWhere((k, _) => whole || asked.contains(k))
            ..addAll(failed);
          _uncheckedDirty = true;
        }
      }
      _check = null;
      _progress = null;
      _save();
    }
    return found;
  }

  void stopCheck() => _check?.stop();

  /// Most a check reads of a site's list of updated titles before it asks title by title.
  static const updatePages = 10;
  static const tailSize = 5;

  /// Entries of [l] (by key) its source says haven't changed since they were last checked, from
  /// its list of updated titles, and when that list was read. Empty when it can't tell.
  Future<({Set<String> ids, int at})> _unchanged(Source s, List<ShelfEntry> l, Stop stop) async {
    final at = DateTime.now().millisecondsSinceEpoch;
    const none = <String>{};
    final times = [for (final e in l) ?e.checked];
    if (times.isEmpty || !await stop.step(s.listsUpdates)) return (ids: none, at: at);
    final since = DateTime.fromMillisecondsSinceEpoch(times.reduce(min));
    // Sites often date updates by the day only.
    const slack = Duration(days: 1);
    final listed = <String>{};
    // How far back the list got: the newest of the last few dates read, since a title edited
    // lately can be listed early with an old chapter's date.
    final tail = <DateTime>[];
    DateTime? reached;
    var complete = false;
    String? cursor;
    try {
      for (var page = 0; page < updatePages; page++) {
        final r = await stop.step(s.updated(since, cursor: cursor));
        var dated = false;
        for (final u in r.items) {
          listed.add('${s.id}:${u.id}');
          if (u.updated case final day?) {
            dated = true;
            tail.add(day);
            if (tail.length > tailSize) tail.removeAt(0);
          }
        }
        if (tail.length == tailSize || r.next == null) reached = tail.isEmpty ? null : tail.reduce((a, b) => a.isAfter(b) ? a : b);
        cursor = r.next;
        if (cursor == null || !dated || (reached != null && reached.isBefore(since.subtract(slack)))) {
          complete = cursor == null;
          break;
        }
      }
    } on Stopped {
      rethrow;
    } on Exception {
      return (ids: none, at: at);
    }
    return (
      ids: {
        for (final e in l)
          if (e.checked != null && !listed.contains(e.key) &&
              (complete || (reached != null && reached.isBefore(DateTime.fromMillisecondsSinceEpoch(e.checked!).subtract(slack)))))
            e.key,
      },
      at: at,
    );
  }

  void _adopt(Map<String, Source> sources, Iterable<LibraryItem> downloaded) {
    if (!all.check) return;
    var any = false;
    for (final i in downloaded) {
      final g = i.gallery, key = g.seriesKey;
      if (!i.isSeries || !sources.containsKey(g.source) || entries.containsKey(key) || leftOut.contains(key)) continue;
      // Its info.json lists the chapters at save time, so newer ones show as new.
      _put(key, g, i.added, const []);
      any = true;
    }
    if (any) _save();
  }

  /// [every] is `off`, `start`, or hours.
  bool checkDue(String every, {bool starting = false}) => switch (every) {
        'off' => false,
        'start' => starting || _owed,
        _ => lastCheck == null || DateTime.now().difference(lastCheck!) >= Duration(hours: int.tryParse(every) ?? 24),
      };

  static bool _same(Gallery a, Gallery b) => mapEquals(_flat(a), _flat(b));
  static Map<String, Object?> _flat(Gallery g) => {...g.toJson(), 'tags': g.tags.map((t) => t.key).join('\n')};

  /// The series without the chapter, and without its chapter list (in hon.db, [chaptersOf]).
  static Gallery _details(Gallery g, {Gallery? keep}) {
    final s = g.chapter.isEmpty ? Gallery.fromJson({...g.toJson(), 'chapters': null}) : g.series;
    s.chapters = [];
    if (s.thumb.isEmpty && keep != null) s.thumb = keep.thumb;
    // A list may give only the small one.
    if (s.cover.isEmpty && keep != null && s.thumb == keep.thumb) s.cover = keep.cover;
    if (s.catalogue.isEmpty && keep != null) s.catalogue = keep.catalogue;
    return s;
  }

  List<String> _known(List<String> ids) => [for (final id in ids.toSet()) if (categories.any((c) => c.id == id)) id];

  ShelfCategory? category(String id) => switch (id) {
        allId => all,
        savedId => saved,
        _ => categories.where((c) => c.id == id).firstOrNull,
      };

  ShelfCategory addCategory(String name) {
    // Not the next number: categories joined by id with another list (library.json an older Hon
    // still writes, or hon.db's while that comes in) must not take each other's.
    final used = {allId, savedId, for (final c in categories) c.id};
    var n = DateTime.now().microsecondsSinceEpoch;
    while (used.contains('c${n.toRadixString(36)}')) {
      n++;
    }
    final c = ShelfCategory('c${n.toRadixString(36)}', name.trim());
    categories.add(c);
    _save();
    return c;
  }

  void renameCategory(String id, String name) {
    category(id)?.name = name.trim();
    _save();
  }

  void moveCategory(int from, int to) {
    if (from < 0 || from >= categories.length) return;
    final c = categories.removeAt(from);
    categories.insert(to.clamp(0, categories.length), c);
    _save();
  }

  /// Titles stay in the library, just not in this category.
  void deleteCategory(String id) {
    categories.removeWhere((c) => c.id == id);
    for (final e in entries.values) {
      if (e.categories.remove(id)) _dirty.add(e.key);
    }
    _save();
  }

  /// Saves sort, display and filter after they were changed in place.
  /// For a category's own settings (sort, filter, layout, checks, imports). Tells [categorySettings]
  /// only: nothing worked out from the titles, nor the other categories' rows, changes.
  void categoryChanged(ShelfCategory c) {
    _headDirty = true;
    db.schedule();
    changed([c.id, _settingsPart], quiet: true);
  }

  /// Any category's own settings.
  Part get categorySettings => part(_settingsPart);
  static const _settingsPart = 'categorySettings';

  @override
  void dispose() {
    _check?.stop();
    super.dispose();
  }

  /// Adds [s]'s favorites (one [folder], or all) to category [into], page by page. Titles already
  /// in the library join the category; nothing is removed. With [untilKnown] it stops at the first
  /// page with nothing new (favorites are newest first). Stops on [stop] or if the category is
  /// deleted meanwhile, keeping what was added.
  Future<({int seen, int added})> importFavorites(Source s, String into,
      {String folder = '', bool untilKnown = false, Stop? stop, void Function(int seen, int added)? onProgress}) async {
    var seen = 0, added = 0;
    String? cursor;
    do {
      final ResultPage r;
      try {
        r = await s.favorites(cursor: cursor, folder: folder, stop: stop);
      } on Stopped {
        break;
      }
      if ((stop?.stopped ?? false) || category(into) == null) break;
      var fresh = 0;
      final now = DateTime.now();
      for (final g in r.items) {
        leftOut.remove(g.seriesKey);
        final e = entries[g.seriesKey];
        if (e == null) {
          _put(g.seriesKey, g, now, [if (into != allId) into]);
        } else if (into != allId && !e.categories.contains(into)) {
          e.categories.add(into);
          _dirty.add(e.key);
        } else {
          continue;
        }
        fresh++;
      }
      seen += r.items.length;
      added += fresh;
      if (fresh > 0) _save();
      onProgress?.call(seen, added);
      if (untilKnown && fresh == 0) break;
      cursor = r.next;
    } while (cursor != null);
    return (seen: seen, added: added);
  }

  /// Pulls every ongoing import, for sources that are signed in.
  Future<void> pullImports(Map<String, Source> sources) async {
    for (final c in [all, ...categories]) {
      for (final i in [...c.imports.where((i) => i.keep)]) {
        final s = sources[i.source];
        if (s == null || !s.signedIn || !s.hasFavorites) continue;
        // Ends when the user stops pulling it.
        final stop = Stop();
        void dropped() {
          if (!c.imports.contains(i) || !i.keep) stop.stop();
        }

        categorySettings.addListener(dropped);
        try {
          await importFavorites(s, c.id, folder: i.folder, untilKnown: true, stop: stop);
        } on Exception {
          // Offline or signed out: try next start.
        } finally {
          categorySettings.removeListener(dropped);
        }
      }
    }
  }

  static List<ShelfEntry> _entriesOf(Object? j) {
    final list = j is Map && j['entries'] is List ? j['entries'] as List : throw FormatException(tr('Not a library file'));
    try {
      final read = [for (final e in list) ?ShelfEntry.fromJson(e)];
      if (list.isEmpty || read.isNotEmpty) return read;
    } on TypeError {
      // Said below.
    }
    throw FormatException(tr('Not a library file'));
  }

  /// How many titles the export [j] has; a [FormatException] when it isn't one.
  static int titlesIn(Object? j) => _entriesOf(j).length;

  /// Replaces everything with an export, once what was there is kept ([earlier]); without that
  /// nothing changes. Files on disk aren't touched.
  Future<void> import(Object? j) => _import(j);

  /// Whether it's written; else the save banner says why, and it's tried again.
  Future<bool> _import(Object? j, {String? from}) async {
    _entriesOf(j);
    await db.change(_keepEarlier, (DateTime.now().microsecondsSinceEpoch, _head(), from));
    _replaceWith(j as Map);
    return db.flush().then((_) => true, onError: (Object _) => false);
  }

  /// The libraries that imports replaced, newest first.
  Future<List<EarlierLibrary>> earlier() => db.read(_earlier, null);

  /// The library now is kept in the place of the one gone back to.
  Future<void> goBack(EarlierLibrary to) async {
    if (await _import(await db.read(_readEarlier, to.key), from: to.key)) await db.change(_dropEarlier, to.key);
  }

  void _replaceWith(Map j) {
    final list = _entriesOf(j);
    _read(j, null, [for (final u in j['updates'] is List ? j['updates'] as List : const []) ?ShelfUpdate.fromJson(u)]);
    entries = {};
    _chapters.clear();
    final known = {for (final c in categories) c.id};
    for (final x in list) {
      x.categories.removeWhere((c) => !known.contains(c));
      _put(x.key, x.gallery, x.added, x.categories);
      entries[x.key]!.checked = x.checked;
    }
    _wipe = _replaced = true;
    _save();
  }
}

typedef EarlierLibrary = ({String key, DateTime at, int titles});

const _earlierKey = 'library.earlier/';
const _mostEarlier = 5;

/// The library as [Shelf.exportJson] gives it, into `meta`: its key has the time and how many
/// titles. Of those there, the oldest goes past [_mostEarlier], but not the one gone back to.
Object? _keepEarlier(Database db, (int, Map<String, dynamic>, String?) a) {
  final (now, head, to) = a;
  final titles = db.select('SELECT count(*) FROM titles').first.columnAt(0) as int;
  if (titles == 0) return null;
  final json = jsonEncode(libraryJson(db, head));
  db.execute('INSERT INTO meta (key, value) VALUES (?, ?)', ['$_earlierKey${'$now'.padLeft(20, '0')}/$titles', gzip.encode(utf8.encode(json))]);
  db.execute("DELETE FROM meta WHERE key IN (SELECT key FROM meta WHERE key LIKE '$_earlierKey%' AND key IS NOT ? ORDER BY key DESC LIMIT -1 OFFSET $_mostEarlier)", [to]);
  return null;
}

/// The library as [Shelf.exportJson] gives it, read where the database is; [head] is its header.
Map<String, dynamic> libraryJson(Database db, Map<String, dynamic> head) {
  final lists = _allChapters(db, null);
  return {
    ...head,
    'updates': [
      for (final r in db.select('SELECT series, chapter, at FROM updates ORDER BY rowid DESC'))
        if (Chapter.fromJson(jsonDecode(r['chapter'] as String)) case final c?)
          ShelfUpdate(r['series'] as String, c, DateTime.fromMicrosecondsSinceEpoch(r['at'] as int)).toJson(),
    ],
    'entries': [
      for (final e in db.select('SELECT added, categories, checked, details FROM titles ORDER BY rowid').map(_entryFrom))
        {...e.toJson(), 'gallery': {...e.gallery.toJson(), if (lists[e.key] case final l?) 'chapters': [for (final c in l) c.toJson()]}},
    ],
  };
}

/// The export [j] goes in the place of hon.db's library, whose header is [head]; or with [add] into
/// it: every title of either, with the categories it has in both, and what both say of the library
/// itself as it is here. [now]: where titles of [j] are that went to another source here since.
void putLibrary(Database db, Map j, {required Map<String, dynamic> head, required bool add, Map<String, String> now = const {}}) {
  final titles = Shelf._entriesOf(j);
  List<T> list<T>(Object? l, T? Function(Object?) read) => [for (final x in l is List ? l : const []) ?read(x)];
  final theirs = list(j['categories'], ShelfCategory.fromJson)..removeWhere((c) => c.id == Shelf.allId || c.id == Shelf.savedId);
  final categories = add ? list(head['categories'], ShelfCategory.fromJson) : <ShelfCategory>[], ids = <String, String>{};
  for (final c in theirs) {
    final same = categories.where((x) => x.id == c.id).firstOrNull ?? (add ? categories.where((x) => x.name.toLowerCase() == c.name.toLowerCase()).firstOrNull : null);
    if (same == null) categories.add(c);
    ids[c.id] = (same ?? c).id;
  }
  final here = {if (add) for (final r in db.select('SELECT key, categories FROM titles')) r['key'] as String: r['categories'] as String};
  final updates = list(j['updates'], ShelfUpdate.fromJson);
  if (add) {
    final told = {for (final u in updates) (u.key, u.chapter.id)};
    for (final r in db.select('SELECT series, chapter, at FROM updates')) {
      final c = Chapter.fromJson(jsonDecode(r['chapter'] as String)), series = r['series'] as String;
      if (c != null && told.add((series, c.id))) updates.add(ShelfUpdate(series, c, DateTime.fromMicrosecondsSinceEpoch(r['at'] as int)));
    }
  } else {
    for (final t in const ['titles', 'chapters', 'summary']) {
      db.execute('DELETE FROM $t');
    }
  }
  final keys = {...here.keys};
  for (final e in titles) {
    e.categories = {for (final c in e.categories) ?ids[c]}.toList();
    final key = now[e.key] ?? e.key, chapters = e.gallery.chapters;
    if (here[key] case final mine?) {
      final both = {if (mine.isNotEmpty) ...(jsonDecode(mine) as List).cast<String>(), ...e.categories};
      db.execute('UPDATE titles SET categories = ? WHERE key = ?', [both.isEmpty ? '' : jsonEncode(both.toList()), key]);
      if (key == e.key && chapters.isNotEmpty && readChapters(db, key).isEmpty) runOps(db, chapterOps(key, chapters));
    } else if (keys.add(key)) {
      e.gallery.chapters = [];
      runOps(db, [insertTitle(e), ...chapterOps(key, chapters)]);
    }
  }
  updates.sort((a, b) => a.at.compareTo(b.at));
  runOps(db, [
    ('DELETE FROM updates', const []),
    _checkExtras,
    for (final u in updates.skip(max(0, updates.length - Shelf.maxUpdates)))
      ('INSERT INTO updates (series, chapter, at) VALUES (?, ?, ?)', [u.key, jsonEncode(u.chapter.toJson()), u.at.microsecondsSinceEpoch]),
  ]);
  Map<String, dynamic> map(Object? m) => m is Map ? m.cast<String, dynamic>() : const {};
  final next = {
    ...{...map(j)}..remove('entries')..remove('updates'),
    if (add) ...head,
    'version': Shelf.version,
    'categories': [for (final c in categories) c.toJson()],
    'leftOut': {...list(j['leftOut'], (k) => k is String ? k : null), if (add) ...list(head['leftOut'], (k) => k is String ? k : null)}.difference(keys).toList(),
    'deleted': {...list(j['deleted'], (k) => k is String ? k : null), if (add) ...list(head['deleted'], (k) => k is String ? k : null)}.toList(),
    'movedTo': {...{...map(j['movedTo'])}..removeWhere((k, _) => keys.contains(k)), if (add) ...map(head['movedTo'])},
  };
  db.execute('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', ['library', jsonEncode(next)]);
}

List<EarlierLibrary> _earlier(Database db, Object? _) => [
      for (final r in db.select("SELECT key FROM meta WHERE key LIKE '$_earlierKey%' ORDER BY key DESC"))
        if ((r['key'] as String).split('/') case [_, final at, final n])
          (key: r['key'] as String, at: DateTime.fromMicrosecondsSinceEpoch(int.parse(at)), titles: int.parse(n)),
    ];

Object? _readEarlier(Database db, String key) =>
    jsonDecode(utf8.decode(gzip.decode(db.select('SELECT value FROM meta WHERE key = ?', [key]).first.columnAt(0) as List<int>)));

Object? _dropEarlier(Database db, String key) {
  db.execute('DELETE FROM meta WHERE key = ?', [key]);
  return null;
}

Map<String, LibraryItem> _bySeries(Library disk) {
  final saved = <String, LibraryItem>{};
  for (final i in disk.items) {
    saved.putIfAbsent(i.gallery.seriesKey, () => i);
  }
  return saved;
}

/// Titles the user added, with their files when saved.
List<LibraryTitle> libraryTitles(Shelf shelf, Library disk) {
  final saved = _bySeries(disk);
  return [for (final e in shelf.entries.values) LibraryTitle(e.key, entry: e, item: saved[e.key] ?? disk.linked(e.key))];
}

/// Downloads › Saved: everything on disk, with its library entry if any.
List<LibraryTitle> savedTitles(Shelf shelf, Library disk) => [
      for (final MapEntry(:key, :value) in _bySeries(disk).entries) LibraryTitle(key, entry: shelf.entries[key], item: value),
    ];

List<LibraryItem> notInLibrary(Shelf shelf, Library disk) =>
    [for (final MapEntry(:key, :value) in _bySeries(disk).entries) if (!shelf.entries.containsKey(key)) value];

int libraryCount(Shelf shelf) => shelf.entries.length;

/// How many of a series' chapter list [listed] are unread through [filter], with the chapters
/// [saved] on disk; null when none are listed.
int? countUnread(List<Chapter> listed, ChapterFilter filter, Set<String> saved, bool Function(String chapter, int pages)? finished) {
  if (listed.isEmpty) return null;
  bool read(Chapter c) => finished != null && finished(c.id, c.pages);
  return pickChapters(listed, filter, (c) => c, isRead: read, isSaved: (c) => saved.contains(c.id)).where((c) => !read(c)).length;
}

/// A new title for hon.db; one already there stays as it is.
Op insertTitle(ShelfEntry e) => (
      'INSERT INTO titles (key, added, categories, checked, details) VALUES (?, ?, ?, ?, ?) ON CONFLICT (key) DO NOTHING',
      [e.key, e.added.microsecondsSinceEpoch, e.categories.isEmpty ? '' : jsonEncode(e.categories), e.checked, encodedGallery(e.gallery)],
    );

List<ShelfEntry> readTitles(Database db, Iterable<String> keys) {
  final of = db.prepare('SELECT key, added, categories, checked, details FROM titles WHERE key = ?');
  try {
    return [for (final k in keys) for (final r in of.select([k])) _entryFrom(r)];
  } finally {
    of.close();
  }
}

const _upsertTitle = '''
INSERT INTO titles (key, added, categories, checked, details) VALUES (?, ?, ?, ?, ?)
ON CONFLICT (key) DO UPDATE SET added = excluded.added, categories = excluded.categories, checked = excluded.checked,
  details = excluded.details''';

ShelfEntry _entryFrom(Row r) => ShelfEntry(
      Gallery.fromJson((jsonDecode(r['details'] as String) as Map).cast<String, dynamic>()),
      DateTime.fromMicrosecondsSinceEpoch(r['added'] as int),
      categories: switch (r['categories'] as String) { '' => null, final c => [for (final x in jsonDecode(c) as List) '$x'] },
      checked: r['checked'] as int?,
    );

(Map?, List<ShelfEntry>, List<ShelfUpdate>, Map<String, Unchecked>, Map<String, List<Chapter>>) _loadLibrary(Database db, int maxUpdates) {
  final head = readMeta(db, 'library');
  return (
    head == null ? null : jsonDecode(head) as Map,
    [for (final r in db.select('SELECT key, added, categories, checked, details FROM titles ORDER BY rowid')) _entryFrom(r)],
    [
      for (final r in db.select('SELECT series, chapter, at FROM updates ORDER BY rowid DESC LIMIT ?', [maxUpdates]))
        if (Chapter.fromJson(jsonDecode(r['chapter'] as String)) case final c?)
          ShelfUpdate(r['series'] as String, c, DateTime.fromMicrosecondsSinceEpoch(r['at'] as int)),
    ],
    {
      if (readMeta(db, 'library.unchecked') case final j?)
        for (final MapEntry(:key, :value) in (jsonDecode(j) as Map).cast<String, List>().entries)
          key: (since: DateTime.fromMillisecondsSinceEpoch(value[0] as int), code: value[1] as String, asked: value.length > 2),
    },
    _updatesCopies(db),
  );
}

Map<String, List<Chapter>> _updatesCopies(Database db) {
  final listed = <String, List<Chapter>>{};
  for (final r in db.select('''SELECT series, id, title, number, posted, pages, language, groups FROM chapters
      WHERE series IN (SELECT series FROM updates)
        AND (series, number) IN (SELECT series, json_extract(chapter, '\$.number') FROM updates) ORDER BY series, pos''')) {
    (listed[r['series'] as String] ??= []).add(chapterFrom(r));
  }
  return listed..removeWhere((_, l) => !hasCopies(l, (c) => c));
}

(Map?, List<ShelfEntry>) _headAndTitles(Database db, List<String> keys) {
  final head = readMeta(db, 'library');
  return (head == null ? null : jsonDecode(head) as Map, readTitles(db, keys));
}

/// A series' chapters, when the list given has lost most of them.
List<Chapter>? _beforeLoss(Database db, (String, List<Chapter>) a) {
  final before = readChapters(db, a.$1);
  return Doubt.stillIn(before, a.$2) * 2 < before.length ? before : null;
}

List<Chapter> _chapterList(Database db, String series) => readChapters(db, series);

Map<String, List<Chapter>> _allChapters(Database db, Object? _) {
  final out = <String, List<Chapter>>{};
  for (final r in db.select('SELECT series, id, title, number, posted, pages, language, groups FROM chapters ORDER BY series, pos')) {
    (out[r['series'] as String] ??= []).add(chapterFrom(r));
  }
  return out;
}

/// Writes a title's new list and says which of it are [newChapters] (none when there was no old
/// one), or null when the list is the same. One the site only lists under a new id isn't new, and
/// its reading and its place in Updates go along: `relisted`, by the old id.
({List<Chapter> fresh, Map<String, Chapter> relisted})? _putChapters(Database db, (String, List<Chapter>, Set<String>, ChapterFilter) a) {
  final (series, list, saved, filter) = a;
  final old = readChapters(db, series);
  String flat(Chapter c) => jsonEncode(c.toJson());
  if (old.length == list.length && Iterable.generate(old.length).every((i) => flat(old[i]) == flat(list[i]))) return null;
  runOps(db, chapterOps(series, list));
  if (old.isEmpty) return (fresh: const [], relisted: const {});
  final again = relisted(old, list);
  if (again.isNotEmpty) {
    final w = ReadingWriter(db);
    try {
      again.forEach((from, to) => w.relisted(series, from, to, keep: saved.contains(from)));
    } finally {
      w.close();
    }
    for (final r in db.select('SELECT rowid, chapter FROM updates WHERE series = ?', [series])) {
      if (again[jsonDecode(r['chapter'] as String)['id']] case final to?) {
        db.execute('UPDATE updates SET chapter = ? WHERE rowid = ?', [jsonEncode(to.toJson()), r['rowid']]);
      }
    }
  }
  return (fresh: newChapters([for (final c in old) again[c.id] ?? c], list, filter, saved: saved), relisted: again);
}

const _withoutExtrasKey = 'library.updates.withoutExtras';
const Op _checkExtras = ('DELETE FROM meta WHERE key = ?', [_withoutExtrasKey]);

/// The updates dropped as [extraCopies], by title.
Map<String, Set<String>> _withoutExtras(Database db, Map<String, (ChapterFilter, Set<String>)> titles) {
  if (readMeta(db, _withoutExtrasKey) != null) return const {};
  final rows = <String, Map<int, (String, int)>>{};
  for (final r in db.select('SELECT rowid, series, chapter, at FROM updates')) {
    (rows[r['series'] as String] ??= {})[r['rowid'] as int] = ('${jsonDecode(r['chapter'] as String)['id']}', r['at'] as int);
  }
  final out = <String, Set<String>>{};
  for (final MapEntry(key: series, value: (filter, saved)) in titles.entries) {
    final found = rows[series] ?? const {};
    final extra = extraCopies({for (final (id, at) in found.values) id: at}, readChapters(db, series), filter, saved: saved);
    if (extra.isEmpty) continue;
    out[series] = extra;
    for (final MapEntry(key: row, value: (id, _)) in found.entries) {
      if (extra.contains(id)) db.execute('DELETE FROM updates WHERE rowid = ?', [row]);
    }
  }
  db.execute('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', [_withoutExtrasKey, '1']);
  return out;
}

/// Chapter lists and summaries of titles no longer in the library: kept until now for an undo.
Object? _tidy(Database db, Object? _) {
  db.execute('DELETE FROM chapters WHERE series NOT IN (SELECT key FROM titles)');
  db.execute('DELETE FROM summary WHERE series NOT IN (SELECT key FROM titles)');
  return null;
}

/// library.json into hon.db, joined with what's there: its titles' details, categories and
/// chapter lists win; titles, categories and updates only hon.db has stay. A file that doesn't
/// read is set aside, and its `.bak` brought in if that one does.
/// [theirs] (hon.db's library header) with what [mine] changed since [base]: categories by id,
/// left-out and deleted titles one by one, the rest field by field.
@visibleForTesting
Map<String, dynamic> mergeHead(Map base, Map mine, Map? theirs) {
  if (theirs == null) return {...mine.cast<String, dynamic>()};
  String enc(Object? x) => jsonEncode(x);
  final out = {...theirs.cast<String, dynamic>()};
  for (final k in const ['all', 'saved', 'lastCheck', 'lastSeen']) {
    if (enc(mine[k]) == enc(base[k])) continue;
    if (mine[k] == null) {
      out.remove(k);
    } else {
      out[k] = mine[k];
    }
  }
  Map<Object?, Map> byId(Map m) => {for (final c in m['categories'] is List ? m['categories'] as List : const []) if (c is Map) c['id']: c};
  final was = byId(base), now = byId(mine), there = byId(theirs);
  out['categories'] = [
    for (final MapEntry(:key, :value) in there.entries)
      if (!(was.containsKey(key) && !now.containsKey(key))) now.containsKey(key) && enc(now[key]) != enc(was[key]) ? now[key] : value,
    for (final MapEntry(:key, :value) in now.entries)
      if (!was.containsKey(key) && !there.containsKey(key)) value,
  ];
  for (final k in const ['leftOut', 'deleted']) {
    Set<Object?> keys(Map m) => {...?(m[k] as List?)};
    final kept = (keys(theirs)..addAll(keys(mine).difference(keys(base))))..removeAll(keys(base).difference(keys(mine)));
    kept.isEmpty ? out.remove(k) : out[k] = kept.toList();
  }
  Map<Object?, Object?> moved(Map m) => {...?(m['movedTo'] as Map?)};
  final at = moved(theirs)
    ..removeWhere((k, _) => moved(base).containsKey(k) && !moved(mine).containsKey(k))
    ..addAll({for (final MapEntry(:key, :value) in moved(mine).entries) if (moved(base)[key] != value) key: value});
  if (at.isEmpty) {
    out.remove('movedTo');
  } else {
    out['movedTo'] = at;
  }
  return out;
}

Object? _importLibrary(Database db, (String, String) a) {
  final (path, mark) = a;
  Map? j;
  for (final f in [File(path), File('$path.bak')]) {
    if (!f.existsSync()) continue;
    try {
      final x = jsonDecode(readText(f));
      if (x is Map) {
        j = x;
        break;
      }
      throw const FormatException('Not an object');
    } on FormatException {
      if (f.path == path) {
        final t = DateTime.now();
        f.renameSync('$path.damaged-${t.year}${'${t.month}'.padLeft(2, '0')}${'${t.day}'.padLeft(2, '0')}-${t.microsecondsSinceEpoch}');
      }
    }
  }
  if (j != null) {
    final had = readMeta(db, 'library');
    final head = had == null ? <String, dynamic>{} : (jsonDecode(had) as Map).cast<String, dynamic>();
    final cats = {
      for (final c in head['categories'] is List ? head['categories'] as List : const []) if (c is Map) c['id']: c,
      for (final c in j['categories'] is List ? j['categories'] as List : const []) if (c is Map) c['id']: c,
    };
    DateTime? later(Object? a, Object? b) {
      final x = DateTime.tryParse('$a'), y = DateTime.tryParse('$b');
      return x == null ? y : y == null || x.isAfter(y) ? x : y;
    }

    head
      ..['categories'] = cats.values.toList()
      ..['all'] = j['all'] ?? head['all']
      ..['saved'] = j['saved'] ?? head['saved']
      ..['lastCheck'] = later(head['lastCheck'], j['lastCheck'])?.toIso8601String()
      ..['lastSeen'] = later(head['lastSeen'], j['lastSeen'])?.toIso8601String()
      ..['leftOut'] = {...?(head['leftOut'] as List?), ...?(j['leftOut'] as List?)}.toList();
    final ops = <Op>[('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', ['library', jsonEncode(head)])];
    final there = {for (final r in db.select('SELECT key, categories, checked FROM titles')) r['key'] as String: r};
    for (final x in j['entries'] is List ? j['entries'] as List : const []) {
      final e = ShelfEntry.fromJson(x);
      if (e == null) continue;
      final g = e.gallery, list = g.chapters;
      g.chapters = [];
      final old = there[e.key];
      final cats = {
        if (old != null && old['categories'] != '') ...[for (final c in jsonDecode(old['categories'] as String) as List) '$c'],
        ...e.categories,
      };
      final checked = [e.checked, old?['checked'] as int?].nonNulls.fold<int?>(null, (a, b) => a == null || b > a ? b : a);
      ops.add((_upsertTitle, [e.key, e.added.microsecondsSinceEpoch, cats.isEmpty ? '' : jsonEncode(cats.toList()), checked, jsonEncode(g.toJson())]));
      if (list.isNotEmpty) ops.addAll(chapterOps(e.key, list));
    }
    final known = {for (final r in db.select('SELECT series, chapter FROM updates')) '${r['series']}\n${jsonDecode(r['chapter'] as String)['id']}'};
    final ups = [for (final u in j['updates'] is List ? j['updates'] as List : const []) ?ShelfUpdate.fromJson(u)];
    for (final u in ups.reversed) {
      if (known.contains('${u.key}\n${u.chapter.id}')) continue;
      ops.add(('INSERT INTO updates (series, chapter, at) VALUES (?, ?, ?)', [u.key, jsonEncode(u.chapter.toJson()), u.at.microsecondsSinceEpoch]));
    }
    ops.addAll(const [(staleAll, []), _checkExtras]);
    runOps(db, ops);
  }
  db.execute('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', ['library.json', mark]);
  return null;
}
