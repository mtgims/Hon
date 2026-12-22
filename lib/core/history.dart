import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import 'change.dart';
import 'db.dart';
import 'hon_db.dart';
import 'models.dart';
import 'settings.dart';
import 'store.dart';
import 'telemetry.dart';

/// Where a chapter was left: the page, and in continuous scroll how far down it the middle of the
/// screen was (0 to 1), which holds on any screen and at any zoom; null for the page as a whole.
typedef Spot = ({int page, double? within});

const Spot chapterStart = (page: 0, within: null);

/// A reading with its gallery: what the reader records and the History screen shows.
class HistoryEntry {
  final Gallery gallery;
  int page;
  double? within;
  DateTime at;

  /// Marked read by hand: counts as read, but History doesn't list it.
  bool marked;

  /// Removed from History's list; its progress still counts. Reading it again lists it again.
  bool hidden;

  /// Read to its end before and opened again: still read, wherever [page] is now.
  bool read;
  HistoryEntry(this.gallery, this.page, this.at, {this.within, this.marked = false, this.hidden = false, this.read = false});

  /// Read, not only marked, and on History's list: what "last read" goes by.
  bool get shown => !marked && !hidden;
}

/// What History keeps in memory of a reading: where, when and how far, without the gallery's
/// details, which stay in the database.
class Progress {
  final String seriesKey, chapter;
  int page;
  double? within;

  /// The chapter's page count when it was read; 0 when unknown.
  final int pages;
  final double? number;
  DateTime at;
  bool marked, hidden, read;
  Progress(this.seriesKey, this.chapter, this.page, this.at, {this.within, this.pages = 0, this.number, this.marked = false, this.hidden = false, this.read = false});

  factory Progress.of(HistoryEntry e) => Progress(e.gallery.seriesKey, e.gallery.chapter, e.page, e.at,
      within: e.within, pages: e.gallery.pages, number: e.gallery.chapterNumber, marked: e.marked, hidden: e.hidden, read: e.read);

  Progress copy() => Progress(seriesKey, chapter, page, at, within: within, pages: pages, number: number, marked: marked, hidden: hidden, read: read);

  Spot get spot => (page: page, within: within);

  String get key => chapter.isEmpty ? seriesKey : '$seriesKey#$chapter';
  bool get shown => !marked && !hidden;
}

/// What History keeps in memory of a series it has anything of: the reading History lists it at
/// (read last, not marked or hidden) and, for a gallery without chapters, its one reading.
class _Head {
  Progress? last, solo;
}

const _upsertRow = '''
INSERT INTO history (series, chapter, page, at, pages, title, number, posted, gallery, marked, hidden, read, spot)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT (series, chapter) DO UPDATE SET page = excluded.page, at = excluded.at, pages = excluded.pages,
  title = excluded.title, number = excluded.number, posted = excluded.posted, gallery = excluded.gallery,
  marked = excluded.marked, hidden = excluded.hidden, read = excluded.read, spot = excluded.spot''';

// Brought in from a history.json an older Hon wrote after this one moved it: what was read later wins.
const _mergeRow = '$_upsertRow WHERE excluded.at > history.at';

const _progressRow = 'UPDATE history SET page = ?, at = ?, marked = ?, hidden = ?, read = ?, spot = ? WHERE series = ? AND chapter = ?';
const _deleteRow = 'DELETE FROM history WHERE series = ? AND chapter = ?';
const _upsertSeries = 'INSERT INTO series (key, details) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET details = excluded.details';
const _keepSeries = 'INSERT INTO series (key, details) VALUES (?, ?) ON CONFLICT (key) DO NOTHING';

/// What was read, kept in hon.db. In memory: each series' [_Head], and the readings of the
/// series used lately ([loadSeries]); a long history stays in the database.
///
/// Its parts are series keys: a series' part moves when anything read in it does, and when its
/// readings come in from the database for someone who asked before they were there.
class History extends ChangeNotifier with Store {
  final Db db;
  final Settings settings;

  /// history.json beside it: brought in the first time, and again when an older Hon wrote it
  /// since. It's never written.
  final String? json;
  History(this.db, this.settings, {this.json}) {
    db.addWriter(_delta);
  }

  /// In memory: for tests and runs that keep nothing.
  factory History.memory(Settings settings, {String? json}) {
    final h = History(Db.memory(honSchema), settings, json: json);
    // Nothing to read in a new one, unless history.json is brought in ([load]).
    if (json == null) h._heads = {};
    return h;
  }

  // Every series with anything read, once read from hon.db; null before.
  Map<String, _Head>? _heads;

  // Series whose readings are here, by chapter id, the one used last at the end.
  final _loaded = <String, Map<String, Progress>>{};

  // How many series keep their readings here. A series page, the reader and a screen of Updates
  // use a few each.
  static const _keep = 64;

  Future<void> load() async {
    try {
      await _import();
    } on StateError {
      // Read below, which says what's wrong.
    }
    await reload();
  }

  /// Whether history.json is to be brought in first ([bringIn]).
  Future<bool> toBringIn() async {
    final (mark, had) = await _mark();
    return mark != null && mark != had;
  }

  Future<void> bringIn() => _import();

  /// Reads the heads from hon.db again, and forgets the series read before. Readings made
  /// meanwhile and not yet written stay.
  Future<void> reload() async {
    await settled();
    await db.flush().then((_) {}, onError: (Object _) {});
    Map<String, _Head> heads;
    try {
      heads = await _readHeads();
    } on StateError {
      // hon.db couldn't be opened: Hon starts without it, says so ([Db.unreadable]) and writes
      // nothing there.
      heads = {};
    }
    _heads = heads;
    _loaded.clear();
    _latest = null;
    // Written after the heads were read: those series come in again with them on top.
    for (final s in {for (final (s, _) in _dirty.keys) s}) {
      _ask(s);
    }
    changedAll();
  }

  Future<(String?, String?)> _mark() async {
    final path = json;
    if (path == null || db.unreadable != null) return (null, null);
    final f = File(path);
    if (!await f.exists()) return (null, null);
    final stat = await f.stat();
    try {
      return ('${stat.modified.microsecondsSinceEpoch}:${stat.size}', await db.read(readMeta, 'history.json'));
    } on Object {
      return (null, null);
    }
  }

  Future<Map<String, _Head>> _readHeads() async {
    try {
      return await Telemetry.span('history.heads', () => db.read(_headsOf, null));
    } on DbDamaged {
      await db.recover();
      await _import(again: true);
      return await db.read(_headsOf, null);
    }
  }

  /// history.json, the first time or when an older Hon wrote it since it was last brought in
  /// (its time and size differ). [again]: the database was replaced by an older copy or started
  /// empty, so it's brought in whatever was noted.
  Future<void> _import({bool again = false}) async {
    final (mark, had) = await _mark();
    if (mark == null || (had == mark && !again)) return;
    final path = json!;
    final ops = await Telemetry.span('history.import', () => JsonFile(path, persist: false).readAs((j) => _importOps(j, merge: had != null)));
    if (ops == null) return;
    await db.writeNow([...ops, (staleAll, const []), ('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', ['history.json', mark])]);
  }

  static List<Op> _importOps(Object? j, {required bool merge}) {
    final ops = <Op>[];
    final carried = <String>{};
    for (final e in _parse(j).values) {
      final g = e.gallery;
      if (g.chapter.isNotEmpty && carried.add(g.seriesKey)) ops.add((merge ? _keepSeries : _upsertSeries, [g.seriesKey, _details(g)]));
      final (sql, args) = _row(e);
      ops.add((merge ? _mergeRow : sql, args));
    }
    return ops;
  }

  // ---------------------------------------------------------------- reading

  /// Whether anything of the series was read: most of a big library wasn't.
  bool anyIn(String seriesKey) => _heads?.containsKey(seriesKey) ?? false;

  /// When something of the series was last read (not marked or hidden); null if never.
  DateTime? lastReadIn(String seriesKey) => _heads?[seriesKey]?.last?.at;

  /// [g]'s reading. A chapter's is known once its series is here ([loadSeries]); until then this
  /// is null and the series is on its way, and its part is told when it's in.
  Progress? of(Gallery g) {
    if (g.chapter.isEmpty && !_loaded.containsKey(g.seriesKey)) {
      if (_heads case final h?) return h[g.seriesKey]?.solo;
    }
    return _series(g.seriesKey)?[g.chapter];
  }

  /// Every reading of the series, by chapter id ('' for a gallery without chapters); null while
  /// it's on its way, as for [of].
  Map<String, Progress>? readingsIn(String seriesKey) {
    final m = _series(seriesKey);
    return m == null ? null : UnmodifiableMapView(m);
  }

  /// Whether the series' readings are here, so [of] and [finished] answer for it.
  bool knows(String seriesKey) => _series(seriesKey, ask: false) != null;

  /// Done when the series' readings are here.
  Future<void> loadSeries(String seriesKey) {
    if (_series(seriesKey, ask: false) != null) return Future.value();
    _ask(seriesKey);
    return _loading[seriesKey]!.future;
  }

  Map<String, Progress>? _series(String s, {bool ask = true}) {
    final m = _loaded.remove(s);
    if (m != null) return _loaded[s] = m;
    // Nothing of it was read: there's nothing to wait for.
    if (_heads case final h? when !h.containsKey(s)) return const {};
    if (ask) _ask(s);
    return null;
  }

  final _loading = <String, Completer<void>>{};

  /// Done when the series being read are in, and the changes that waited for them made.
  Future<void> settled() async {
    while (_loading.isNotEmpty) {
      await Future.wait([for (final c in _loading.values) c.future]);
    }
  }

  /// [settled], then written.
  Future<void> flush() async {
    await settled();
    await db.flush();
  }
  final _wanted = <String>[];

  void _ask(String s) {
    if (_loading.containsKey(s)) return;
    _loading[s] = Completer();
    _wanted.add(s);
    // What's asked for in one go (a screen of rows) is read together.
    if (_wanted.length == 1) scheduleMicrotask(_readWanted);
  }

  Future<void> _readWanted() async {
    final keys = [..._wanted];
    _wanted.clear();
    Map<String, Map<String, Progress>> got;
    try {
      got = await db.read(_seriesOf, keys);
    } on Object {
      // Nothing to read from (hon.db unreadable): what's done here stays in memory.
      got = {for (final k in keys) k: <String, Progress>{}};
    }
    final told = <String>[];
    var edited = false;
    for (final s in keys) {
      final c = _loading.remove(s);
      final m = got[s] ?? {};
      for (final MapEntry(key: (series, chapter), :value) in _dirty.entries) {
        if (series != s) continue;
        if (value == null) {
          m.remove(chapter);
        } else {
          m[chapter] = value;
        }
      }
      _loaded.remove(s);
      _loaded[s] = m;
      for (final f in _waiting.remove(s) ?? const <void Function(Map<String, Progress>)>[]) {
        f(m);
        edited = true;
      }
      _headOf(s);
      told.add(s);
      c?.complete();
    }
    _trim(keys);
    if (edited) {
      _touched.addAll(told);
      _save();
    } else {
      changed(told);
    }
  }

  // Series used least lately go, unless they hold readings not written yet or were just [used].
  void _trim(Iterable<String> used) {
    if (_loaded.length <= _keep) return;
    final busy = {for (final (s, _) in _dirty.keys) s, ...used};
    for (final s in [..._loaded.keys]) {
      if (_loaded.length <= _keep) break;
      if (!busy.contains(s)) _loaded.remove(s);
    }
  }

  /// The series' [_Head] again from its readings, which are here.
  void _headOf(String s) {
    final heads = _heads;
    if (heads == null) return;
    final m = _loaded[s]!;
    if (m.isEmpty) {
      if (heads.remove(s) != null) _latest = null;
      return;
    }
    Progress? last;
    for (final e in m.values) {
      if (e.shown && (last == null || e.at.isAfter(last.at))) last = e;
    }
    final h = heads[s] ??= _Head();
    if (!identical(h.last, last)) _latest = null;
    h
      ..last = last
      ..solo = m[''];
  }

  /// Read to the last page once, or marked read; false while its series is on its way ([of]).
  bool finished(Gallery g) => _finished(of(g), g.pages);

  /// At its last page now, or marked read: a reading [finished] but opened again isn't.
  bool atEnd(Gallery g) => _atEnd(of(g), g.pages);

  static bool _finished(Progress? h, int pages) => h != null && (h.read || _atEnd(h, pages));

  /// Whether [h] says its chapter of [pages] pages was read: for code that has the rows itself.
  static bool isFinished(Progress? h, int pages) => _finished(h, pages);

  static bool _atEnd(Progress? h, int pages) {
    if (h == null) return false;
    final n = h.pages > 0 ? h.pages : pages;
    return h.marked || (n > 0 && h.page >= n - 1);
  }

  /// One per series (or gallery), newest first: the chapter read last. Kept until the history
  /// changes.
  List<Progress> get latest {
    if (_latest case (final at, final l)? when at == generation) return l;
    final l = List<Progress>.unmodifiable([for (final h in _heads?.values ?? const <_Head>[]) ?h.last]..sort((a, b) => b.at.compareTo(a.at)));
    _latest = (generation, l);
    return l;
  }

  (int, List<Progress>)? _latest;

  /// Of [latest] from [from] on, up to [count] with their galleries, from the database; with a
  /// [query], only those whose title has it. Also says where in [latest] the next page starts
  /// (null at its end).
  Future<(List<HistoryEntry>, int?)> latestEntries({int from = 0, int count = 50, String query = ''}) async {
    final l = latest;
    if (from >= l.length) return (const <HistoryEntry>[], null);
    // What's still to be written is written first, so every row is there.
    await db.flush().then((_) {}, onError: (Object _) {});
    final (rows, next) = await db.read(_page, (keys: [for (final p in l.skip(from)) (p.seriesKey, p.chapter)], count: count, query: query.trim().toLowerCase()));
    return (
      [
        for (final (i, g) in rows)
          if (l[from + i] case final p) HistoryEntry(g, p.page, p.at, within: p.within, marked: p.marked, hidden: p.hidden, read: p.read),
      ],
      next == null ? null : from + next,
    );
  }

  /// Every reading of the series with its gallery, by key, from the database.
  Future<Map<String, HistoryEntry>> entriesIn(String seriesKey) async {
    await loadSeries(seriesKey);
    final mine = [...?_loaded[seriesKey]?.values];
    if (mine.isEmpty) return const {};
    await db.flush().then((_) {}, onError: (Object _) {});
    final (rows, _) = await db.read(_page, (keys: [for (final p in mine) (p.seriesKey, p.chapter)], count: mine.length, query: ''));
    return {
      for (final (i, g) in rows)
        if (mine[i] case final p) p.key: HistoryEntry(g, p.page, p.at, within: p.within, marked: p.marked, hidden: p.hidden, read: p.read),
    };
  }

  /// Every reading, from the database, with what isn't written yet.
  @visibleForTesting
  Future<Map<String, Progress>> everything() async {
    final all = await db.read(_allOf, null);
    for (final MapEntry(key: (series, chapter), :value) in _dirty.entries) {
      final key = chapter.isEmpty ? series : '$series#$chapter';
      if (value == null) {
        all.remove(key);
      } else {
        all[key] = value;
      }
    }
    return all;
  }

  /// history.json as Hon wrote it before hon.db: chapters carry no series details, which one
  /// entry of the series carries.
  static Map<String, HistoryEntry> _parse(Object? j) {
    final entries = <String, HistoryEntry>{};
    if (j is! List) throw const FormatException('Not a list');
    final series = <String, Gallery>{};
    for (final e in j) {
      final g = e['gallery'] as Map;
      if (g['title'] != null) series.putIfAbsent('${g['source'] ?? 'local'}:${g['id'] ?? ''}', () => Gallery.fromJson(g.cast<String, dynamic>()));
    }
    for (final e in j) {
      final m = (e['gallery'] as Map).cast<String, dynamic>();
      final s = m['title'] == null ? series['${m['source'] ?? 'local'}:${m['id'] ?? ''}'] : null;
      final g = s == null ? Gallery.fromJson(m) : _chapterOf(s, m);
      entries[g.key] = HistoryEntry(g, (e['page'] as num).toInt(),
          DateTime.tryParse('${e['at']}') ?? DateTime(2000), marked: e['marked'] == true, hidden: e['hidden'] == true, read: e['read'] == true);
    }
    return entries;
  }

  @visibleForTesting
  static Map<String, HistoryEntry> parseJson(Object? j) => _parse(j);

  static Gallery _chapterOf(Gallery s, Map<String, dynamic> m) => Gallery(
        source: s.source,
        id: s.id,
        title: s.title,
        titleAlt: s.titleAlt,
        category: s.category,
        uploader: s.uploader,
        thumb: s.thumb,
        url: s.url,
        description: s.description,
        pages: (m['pages'] as num?)?.toInt() ?? 0,
        favorites: s.favorites,
        rating: s.rating,
        posted: DateTime.tryParse('${m['posted']}'),
        tags: s.tags,
        chapter: '${m['chapter'] ?? ''}',
        chapterTitle: m['chapterTitle'] as String? ?? '',
        chapterNumber: (m['chapterNumber'] as num?)?.toDouble(),
      );

  /// A series' details as `series` keeps them: the gallery without what's the chapter's own.
  static String _details(Gallery g) {
    final j = g.toJson()
      ..remove('chapter')
      ..remove('chapterTitle')
      ..remove('chapterNumber')
      ..remove('pages')
      ..remove('posted');
    return jsonEncode(j);
  }

  static Op _row(HistoryEntry e) {
    final g = e.gallery;
    return (_upsertRow, [
      g.seriesKey, g.chapter, e.page, e.at.microsecondsSinceEpoch, g.pages, g.chapterTitle, g.chapterNumber, g.posted?.toIso8601String(),
      g.chapter.isEmpty ? encodedGallery(g) : null, e.marked ? 1 : 0, e.hidden ? 1 : 0, e.read ? 1 : 0, e.within,
    ]);
  }

  // ---------------------------------------------------------------- writing

  // Readings made in this run and not written yet, with their galleries.
  final _fresh = <(String, String), HistoryEntry>{};
  // Readings changed and not written yet, by series and chapter; null for one that went.
  final _dirty = <(String, String), Progress?>{};
  bool _cleared = false;
  // The details last written per series in this run, so page turns don't write them again.
  final _detailsWritten = <String, String>{};
  // Changes to series whose readings are on their way, made once they're in.
  final _waiting = <String, List<void Function(Map<String, Progress>)>>{};

  List<Op> _delta() {
    final ops = <Op>[];
    if (_cleared) {
      ops
        ..add(('DELETE FROM history', const []))
        ..add(('DELETE FROM series', const []))
        ..add((staleAll, const []));
      _detailsWritten.clear();
      _cleared = false;
    }
    for (final MapEntry(key: k, value: p) in _dirty.entries) {
      final (series, chapter) = k;
      if (p == null) {
        ops.add((_deleteRow, [series, chapter]));
      } else if (_fresh[k] case final e?) {
        final g = e.gallery;
        if (g.chapter.isNotEmpty) {
          final d = _details(g);
          if (_detailsWritten[g.seriesKey] != d) {
            ops.add((_upsertSeries, [g.seriesKey, d]));
            _detailsWritten[g.seriesKey] = d;
          }
        }
        e
          ..page = p.page
          ..within = p.within
          ..at = p.at
          ..marked = p.marked
          ..hidden = p.hidden
          ..read = p.read;
        ops.add(_row(e));
      } else {
        ops.add((_progressRow, [p.page, p.at.microsecondsSinceEpoch, p.marked ? 1 : 0, p.hidden ? 1 : 0, p.read ? 1 : 0, p.within, series, chapter]));
      }
    }
    for (final series in {for (final (series, _) in _dirty.keys) series}) {
      ops.add((staleSeries, [series]));
    }
    _dirty.clear();
    _fresh.clear();
    return ops;
  }

  /// Runs [f] on the series' readings, now if they're here, else once they are. False when it
  /// waits.
  bool _edit(String s, void Function(Map<String, Progress> m) f) {
    var m = _series(s, ask: false);
    if (m != null && identical(m, const <String, Progress>{})) m = _loaded[s] = {};
    if (m == null) {
      (_waiting[s] ??= []).add(f);
      _ask(s);
      return false;
    }
    f(m);
    _headOf(s);
    _trim([s]);
    return true;
  }

  // Series changed since they were last told, told together once the change is done.
  final _touched = <String>{};

  void _dirtied(Progress p) {
    _touched.add(p.seriesKey);
    _dirty[(p.seriesKey, p.chapter)] = p;
  }

  void _save() {
    db.schedule();
    _tell();
  }

  void _tell({bool quiet = false}) {
    final parts = [..._touched];
    _touched.clear();
    changed(parts, quiet: quiet);
  }

  // Written a few seconds after the last page turn, or when the reader closes or the app leaves.
  static const _whileReading = Duration(seconds: 5);

  /// [quiet] is for page turns: saved, but listeners only hear at [settle], so turning a page
  /// doesn't rebuild everything showing progress.
  void record(Gallery g, int page, {double? within, bool quiet = false}) {
    if (!settings.b('priv.history')) return;
    final at = DateTime.now();
    var known = false;
    final now = _edit(g.seriesKey, (m) {
      final old = m[g.chapter];
      known = old != null;
      final e = HistoryEntry(g, page, at, within: within);
      final p = Progress.of(e);
      p.read = e.read = old != null && _finished(old, g.pages) && !_atEnd(p, g.pages);
      _putFresh(m, e, p);
    });
    if (!now) return;
    if (quiet && known) {
      _quiet = true;
      db.schedule(after: _whileReading);
      _tell(quiet: true);
    } else {
      _save();
    }
  }

  bool _quiet = false;

  void _putFresh(Map<String, Progress> m, HistoryEntry e, Progress p) {
    _fresh[(p.seriesKey, p.chapter)] = e;
    m[p.chapter] = p;
    _dirtied(p);
  }

  void _remove(Map<String, Progress> m, String series, String chapter) {
    final e = m.remove(chapter);
    if (e == null) return;
    _fresh.remove((series, chapter));
    _touched.add(series);
    _dirty[(series, chapter)] = null;
  }

  void settle() {
    if (!_quiet) return;
    _quiet = false;
    _save();
  }

  /// Ones being read move to their last page; the rest get a mark. Nothing is kept while
  /// history is off.
  void markRead(Iterable<Gallery> galleries) {
    if (!settings.b('priv.history')) return;
    final now = DateTime.now();
    _bySeries(galleries, (m, g) {
      final e = m[g.chapter];
      if (e == null) {
        final n = HistoryEntry(g, g.pages > 0 ? g.pages - 1 : 0, now, marked: true);
        _putFresh(m, n, Progress.of(n));
        return;
      }
      final pages = e.pages > 0 ? e.pages : g.pages;
      if (pages > 0) {
        e
          ..page = pages - 1
          ..within = null
          ..read = false;
      } else {
        e.marked = true;
      }
      _dirtied(e);
    });
  }

  /// Read and marked chapters become unread.
  void markUnread(Iterable<Gallery> galleries) => _bySeries(galleries, (m, g) => _remove(m, g.seriesKey, g.chapter));

  void _bySeries(Iterable<Gallery> galleries, void Function(Map<String, Progress> m, Gallery g) f) {
    final by = <String, List<Gallery>>{};
    for (final g in galleries) {
      (by[g.seriesKey] ??= []).add(g);
    }
    for (final MapEntry(key: s, value: gs) in by.entries) {
      _edit(s, (m) {
        for (final g in gs) {
          f(m, g);
        }
      });
    }
    _save();
  }

  /// Sets [moved] unless what's there was read later. Returns each one's progress before, for
  /// [putBack].
  Future<Map<(String, String), Progress?>> put(Iterable<HistoryEntry> moved) async {
    final list = [...moved];
    await Future.wait({for (final e in list) e.gallery.seriesKey}.map(loadSeries));
    final before = <(String, String), Progress?>{};
    for (final e in list) {
      final g = e.gallery;
      _edit(g.seriesKey, (m) {
        final had = m[g.chapter];
        if (had != null && had.at.isAfter(e.at)) return;
        before[(g.seriesKey, g.chapter)] = had?.copy();
        _putFresh(m, e, Progress.of(e));
      });
    }
    if (before.isNotEmpty) _save();
    return before;
  }

  /// What [put] changed goes back. A reading that was there gets its progress back; its row
  /// keeps the gallery [put] gave it, which is of the same chapter.
  void putBack(Map<(String, String), Progress?> before) {
    for (final MapEntry(key: (s, chapter), :value) in before.entries) {
      _edit(s, (m) {
        if (value == null) {
          _remove(m, s, chapter);
        } else {
          _fresh.remove((s, chapter));
          m[chapter] = value;
          _dirtied(value);
        }
      });
    }
    if (before.isNotEmpty) _save();
  }

  void clear() {
    _heads = {};
    _loaded.clear();
    _latest = null;
    _waiting.clear();
    _touched.clear();
    _fresh.clear();
    _dirty.clear();
    _cleared = true;
    db.schedule();
    changedAll();
  }

  /// Takes a series (or gallery) off the list, keeping what was read. Returns what to [unhide].
  Future<List<String>> hide(String seriesKey) async {
    await loadSeries(seriesKey);
    final chapters = <String>[];
    _edit(seriesKey, (m) {
      for (final e in m.values) {
        if (e.hidden || e.marked) continue;
        _dirtied(e..hidden = true);
        chapters.add(e.chapter);
      }
    });
    if (chapters.isNotEmpty) _save();
    return chapters;
  }

  void unhide(String seriesKey, List<String> chapters) {
    _edit(seriesKey, (m) {
      for (final c in chapters) {
        if (m[c] case final e?) _dirtied(e..hidden = false);
      }
    });
    _save();
  }
}

// ---------------------------------------------------------------- run where the database is

Progress _progressFrom(Row r, String series) => Progress(series, r['chapter'] as String, r['page'] as int,
    DateTime.fromMicrosecondsSinceEpoch(r['at'] as int),
    within: (r['spot'] as num?)?.toDouble(), pages: r['pages'] as int, number: (r['number'] as num?)?.toDouble(),
    marked: r['marked'] != 0, hidden: r['hidden'] != 0, read: r['read'] != 0);

const _cols = 'series, chapter, page, pages, number, at, marked, hidden, read, spot';

/// Every series with anything read, with its [_Head]. Made where the database is: sending it
/// costs the UI thread nothing, building it would.
Map<String, _Head> _headsOf(Database db, Object? _) {
  final heads = <String, _Head>{};
  for (final r in db.select('SELECT DISTINCT series FROM history')) {
    heads[r.columnAt(0) as String] = _Head();
  }
  // SQLite takes a bare column's value from the row MAX() picked.
  for (final r in db.select('SELECT $_cols, MAX(at) FROM history WHERE marked = 0 AND hidden = 0 GROUP BY series')) {
    final s = r['series'] as String;
    heads[s]?.last = _progressFrom(r, s);
  }
  for (final r in db.select("SELECT $_cols FROM history WHERE chapter = ''")) {
    final s = r['series'] as String, h = heads[s]!;
    // The same reading as [last] when it's that: one object, as the series' readings have it.
    h.solo = h.last != null && h.last!.chapter.isEmpty ? h.last : _progressFrom(r, s);
  }
  return heads;
}

/// [keys]' readings, by series and chapter.
Map<String, Map<String, Progress>> _seriesOf(Database db, List<String> keys) {
  final out = <String, Map<String, Progress>>{};
  final st = db.prepare('SELECT $_cols FROM history WHERE series = ?');
  try {
    for (final s in keys) {
      out[s] = {for (final r in st.select([s])) r['chapter'] as String: _progressFrom(r, s)};
    }
  } finally {
    st.close();
  }
  return out;
}

Map<String, Progress> _allOf(Database db, Object? _) => {
      for (final r in db.select('SELECT $_cols FROM history'))
        if (_progressFrom(r, r['series'] as String) case final p) p.key: p,
    };

/// Of [keys] (series, chapter), the galleries of the first [count] whose title has [query], each
/// with its index in [keys]; and the index to go on from (null at the end).
(List<(int, Gallery)>, int?) _page(Database db, ({List<(String, String)> keys, int count, String query}) a) {
  final out = <(int, Gallery)>[];
  final details = <String, Gallery?>{};
  final row = db.prepare('SELECT pages, title, number, posted, gallery FROM history WHERE series = ? AND chapter = ?');
  final ser = db.prepare('SELECT details FROM series WHERE key = ?');
  try {
    for (final (i, (series, chapter)) in a.keys.indexed) {
      if (out.length >= a.count) return (out, i);
      final g = _gallery(row, ser, details, series, chapter);
      if (g == null) continue;
      if (a.query.isNotEmpty && !'${g.title} ${g.titleAlt}'.toLowerCase().contains(a.query)) continue;
      out.add((i, g));
    }
  } finally {
    row.close();
    ser.close();
  }
  return (out, null);
}

Gallery? _gallery(PreparedStatement row, PreparedStatement ser, Map<String, Gallery?> details, String series, String chapter) {
  final r = row.select([series, chapter]);
  if (r.isEmpty) return null;
  final x = r.first;
  if (chapter.isEmpty) {
    final j = x['gallery'] as String?;
    return j == null ? null : Gallery.fromJson((jsonDecode(j) as Map).cast<String, dynamic>());
  }
  final s = details.putIfAbsent(series, () {
    final d = ser.select([series]);
    return d.isEmpty ? null : Gallery.fromJson((jsonDecode(d.first.columnAt(0) as String) as Map).cast<String, dynamic>());
  });
  if (s == null) return null;
  return History._chapterOf(s, {'pages': x['pages'], 'posted': x['posted'], 'chapter': chapter, 'chapterTitle': x['title'], 'chapterNumber': x['number']});
}
