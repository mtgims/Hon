import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'change.dart';
import 'models.dart';
import 'settings.dart';
import 'store.dart';
import 'telemetry.dart';

class HistoryEntry {
  final Gallery gallery;
  int page;
  DateTime at;

  /// Marked read by hand: counts as read, but History doesn't list it.
  bool marked;

  /// Removed from History's list; its progress still counts. Reading it again lists it again.
  bool hidden;

  /// Read to its end before and opened again: still read, wherever [page] is now.
  bool read;
  HistoryEntry(this.gallery, this.page, this.at, {this.marked = false, this.hidden = false, this.read = false});

  /// Read, not only marked, and on History's list: what "last read" goes by.
  bool get shown => !marked && !hidden;

  // Its JSON as last saved, with the series' details or without (see [History._encoded]).
  String? _full, _slim;
}

/// A series' reading: its chapters History has, by chapter id, and the one read last.
class _Reading {
  final chapters = <String, HistoryEntry>{};
  HistoryEntry? last;

  void add(HistoryEntry e) {
    chapters[e.gallery.chapter] = e;
    if (e.shown && (last == null || e.at.isAfter(last!.at))) last = e;
  }

  /// [old] became [e]. False when that can't be told without counting again.
  bool replace(HistoryEntry old, HistoryEntry e) {
    chapters[e.gallery.chapter] = e;
    if (e.shown && (last == null || !e.at.isBefore(last!.at))) {
      last = e;
      return true;
    }
    return !identical(last, old);
  }

  /// [last] again from the chapters, after one of them changed where it is or went.
  void recount() {
    last = null;
    for (final e in chapters.values) {
      if (e.shown && (last == null || e.at.isAfter(last!.at))) last = e;
    }
  }
}

/// Its parts are series keys: a series' part moves when anything read in it does.
class History extends ChangeNotifier with Store {
  final JsonFile file;
  final Settings settings;
  History(this.file, this.settings);
  Map<String, HistoryEntry> entries = {};

  Future<void> load() async {
    final read = await file.readAs(_parseWithSeries);
    entries = read?.$1 ?? {};
    _bySeries = read?.$2;
    _edited.clear();
  }

  /// Whether anything of the series was read: most of a big library wasn't, and its unread
  /// counts then need no lookup per chapter.
  bool anyIn(String seriesKey) => _series.containsKey(seriesKey);

  /// When something of the series was last read (not marked or hidden); null if never.
  DateTime? lastReadIn(String seriesKey) => _series[seriesKey]?.last?.at;

  // Per series, kept up to date by every change; a change to one series counts only that one again.
  Map<String, _Reading>? _bySeries;
  Map<String, _Reading> get _series {
    final m = _bySeries ??= Telemetry.time<Map<String, _Reading>>('history.bySeries', () => _summary(entries), () => {'entries': entries.length});
    for (final k in _edited) {
      m[k]?.recount();
    }
    _edited.clear();
    return m;
  }

  // Series with entries changed where they are (marked, hidden), counted again once when next asked:
  // marking a long series read changes every chapter.
  final _edited = <String>{};

  static Map<String, _Reading> _summary(Map<String, HistoryEntry> entries) {
    final m = <String, _Reading>{};
    for (final e in entries.values) {
      (m[e.gallery.seriesKey] ??= _Reading()).add(e);
    }
    return m;
  }

  // The summary is made where the file is read: for a long history it takes tens of ms.
  static (Map<String, HistoryEntry>, Map<String, _Reading>) _parseWithSeries(Object? j) {
    final entries = _parse(j);
    return (entries, _summary(entries));
  }

  static Map<String, HistoryEntry> _parse(Object? j) {
    final entries = <String, HistoryEntry>{};
    if (j is! List) throw const FormatException('Not a list');
    // Chapters are saved without their series' details, which one entry of the series carries.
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

  // Series changed since they were last told, told together once the change is done.
  final _touched = <String>{};

  void _touch(HistoryEntry? e) {
    if (e == null) return;
    _touched.add(e.gallery.seriesKey);
    e
      .._full = null
      .._slim = null;
  }

  // Each entry's JSON is kept between saves (on the entry): a big history is tens of thousands
  // of entries, saved after every page turn.

  static String _entryJson(HistoryEntry e, String gallery) =>
      '{"gallery":$gallery,"page":${e.page},"at":"${e.at.toIso8601String()}"${e.marked ? ',"marked":true' : ''}${e.hidden ? ',"hidden":true' : ''}${e.read ? ',"read":true' : ''}}';

  /// The first save would encode every entry, so that's done beforehand: from the file on
  /// another isolate, then given to the entries that didn't change since.
  Future<void> warmSave() {
    final w = _warm();
    file.waitFor = w.catchError((Object _) {});
    return w;
  }

  Future<void> _warm() async {
    final then = versionsNow();
    final encoded = await file.readAs(_encodeAll);
    Telemetry.log('mark', {'name': 'warmHistory.arrived', 'n': encoded?.length});
    if (encoded == null) return;
    await inSlices(encoded, (x) {
      final (key, full, json) = x;
      final e = entries[key];
      if (e == null || versionOf(e.gallery.seriesKey) != then(e.gallery.seriesKey)) return;
      if (full) {
        e._full ??= json;
      } else {
        e._slim ??= json;
      }
    });
  }

  static List<(String, bool, String)> _encodeAll(Object? j) {
    final carried = <String>{};
    return [
      for (final e in _parse(j).values)
        (e.gallery.key, e.gallery.chapter.isEmpty || !carried.contains(e.gallery.seriesKey), _json(e, carried)),
    ];
  }

  RawJson _encoded() {
    final carried = <String>{};
    final parts = <String>['['];
    for (final e in entries.values) {
      if (parts.length > 1) parts.add(',');
      parts.add(_json(e, carried));
    }
    return RawJson.parts(parts..add(']'));
  }

  /// The first entry of each series carries its details; [carried] lists those seen.
  static String _json(HistoryEntry e, Set<String> carried) {
    final g = e.gallery;
    return g.chapter.isEmpty || carried.add(g.seriesKey)
          ? e._full ??= _entryJson(e, encodedGallery(g))
          : e._slim ??= _entryJson(e, jsonEncode({
              'source': g.source,
              'id': g.id,
              'chapter': g.chapter,
              'chapterTitle': g.chapterTitle,
              if (g.chapterNumber != null) 'chapterNumber': g.chapterNumber,
              if (g.pages > 0) 'pages': g.pages,
              if (g.posted != null) 'posted': g.posted!.toIso8601String(),
            }));
  }

  void _save() {
    file.schedule(_encoded);
    _tell();
  }

  void _tell({bool quiet = false}) {
    final parts = [..._touched];
    _touched.clear();
    changed(parts, quiet: quiet);
  }

  // A big history is megabytes, rewritten whole: not once per page turned.
  static const _whileReading = Duration(seconds: 20);

  /// [quiet] is for page turns: saved, but listeners only hear at [settle], so turning a page
  /// doesn't rebuild everything showing progress.
  void record(Gallery g, int page, {bool quiet = false}) {
    if (!settings.b('priv.history')) return;
    final old = entries[g.key];
    final e = HistoryEntry(g, page, DateTime.now());
    e.read = old != null && _finished(old, g.pages) && !_atEnd(e, g.pages);
    _put(e);
    final known = old != null;
    if (quiet && known) {
      _quiet = true;
      file.schedule(_encoded, after: _whileReading);
      _tell(quiet: true);
    } else {
      _save();
    }
  }

  bool _quiet = false;

  void _put(HistoryEntry e) {
    final old = entries[e.gallery.key];
    _touch(entries[e.gallery.key] = e);
    final r = _bySeries?[e.gallery.seriesKey];
    if (old == null) {
      if (_bySeries case final m?) (m[e.gallery.seriesKey] ??= _Reading()).add(e);
    } else if (r != null && !r.replace(old, e)) {
      r.recount();
    }
  }

  HistoryEntry? _remove(String key) {
    final e = entries.remove(key);
    if (e == null) return null;
    _touch(e);
    if (_bySeries?[e.gallery.seriesKey] case final r?) {
      r.chapters.remove(e.gallery.chapter);
      if (r.chapters.isEmpty) {
        _bySeries!.remove(e.gallery.seriesKey);
      } else if (identical(r.last, e)) {
        r.recount();
      }
    }
    return e;
  }

  /// For changes made to an entry where it is.
  void _changed(HistoryEntry? e) {
    _touch(e);
    if (e != null && _bySeries != null) _edited.add(e.gallery.seriesKey);
  }

  /// Read to the last page once, or marked read.
  bool finished(Gallery g) => finishedKey(g.key, g.pages);

  /// At its last page now, or marked read: a reading [finished] but opened again isn't.
  bool atEnd(Gallery g) => _atEnd(entries[g.key], g.pages);

  /// [pages] is used when the reading didn't record a page count.
  bool finishedKey(String key, int pages) => _finished(entries[key], pages);

  /// [finishedKey] for the series' chapters by id ('' for a title without chapters); null when
  /// nothing of it was read. Looking chapters up within their series spares a key per chapter.
  bool Function(String chapter, int pages)? finishedIn(String seriesKey) {
    final r = _series[seriesKey];
    return r == null ? null : (chapter, pages) => _finished(r.chapters[chapter], pages);
  }

  static bool _finished(HistoryEntry? h, int pages) => h != null && (h.read || _atEnd(h, pages));

  static bool _atEnd(HistoryEntry? h, int pages) {
    if (h == null) return false;
    final n = h.gallery.pages > 0 ? h.gallery.pages : pages;
    return h.marked || (n > 0 && h.page >= n - 1);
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
    for (final g in galleries) {
      final e = entries[g.key];
      if (e == null) {
        _put(HistoryEntry(g, g.pages > 0 ? g.pages - 1 : 0, now, marked: true));
        continue;
      }
      final pages = e.gallery.pages > 0 ? e.gallery.pages : g.pages;
      if (pages > 0) {
        e
          ..page = pages - 1
          ..read = false;
      } else {
        e.marked = true;
      }
      _changed(e);
    }
    _save();
  }

  /// Read and marked chapters become unread.
  void markUnread(Iterable<String> keys) {
    var changed = false;
    for (final k in keys) {
      changed = _remove(k) != null || changed;
    }
    if (changed) _save();
  }

  /// Sets [moved] unless what's there was read later. Returns each key's entry before, for [putBack].
  Map<String, HistoryEntry?> put(Iterable<HistoryEntry> moved) {
    final before = <String, HistoryEntry?>{};
    for (final e in moved) {
      final had = entries[e.gallery.key];
      if (had != null && had.at.isAfter(e.at)) continue;
      before[e.gallery.key] = had;
      _put(e);
    }
    if (before.isNotEmpty) _save();
    return before;
  }

  void putBack(Map<String, HistoryEntry?> before) {
    for (final MapEntry(:key, :value) in before.entries) {
      if (value == null) {
        _remove(key);
      } else {
        _put(value);
      }
    }
    if (before.isNotEmpty) _save();
  }

  HistoryEntry? remove(String key) {
    final e = _remove(key);
    _save();
    return e;
  }

  void restore(HistoryEntry e) {
    _put(e);
    _save();
  }

  void clear() {
    entries.clear();
    _bySeries = null;
    _edited.clear();
    _touched.clear();
    file.schedule(_encoded);
    changedAll();
  }

  /// Newest first, without hand marks.
  List<HistoryEntry> get sorted => entries.values.where((e) => !e.marked && !e.hidden).toList()..sort((a, b) => b.at.compareTo(a.at));

  /// One per series (or gallery), newest first: the chapter read last. Kept until the history
  /// changes; only those are sorted, not every chapter ever read.
  List<HistoryEntry> get latest {
    if (_latest case (final at, final l) when at == generation) return l;
    final l = List<HistoryEntry>.unmodifiable([for (final r in _series.values) ?r.last]..sort((a, b) => b.at.compareTo(a.at)));
    _latest = (generation, l);
    return l;
  }

  (int, List<HistoryEntry>)? _latest;

  /// Takes a series (or gallery) off the list, keeping what was read. Returns what to [unhide].
  List<String> hide(String seriesKey) {
    final keys = [
      for (final e in entries.values)
        if (e.gallery.seriesKey == seriesKey && !e.hidden && !e.marked) e.gallery.key
    ];
    for (final k in keys) {
      _changed(entries[k]!..hidden = true);
    }
    if (keys.isNotEmpty) _save();
    return keys;
  }

  void unhide(List<String> keys) {
    for (final k in keys) {
      _changed(entries[k]?..hidden = false);
    }
    _save();
  }
}
