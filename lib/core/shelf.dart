import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'chapter_filter.dart';
import 'change.dart';
import 'library.dart';
import 'models.dart';
import 'store.dart';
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

/// The user's own list of titles (`library.json`), separate from site accounts and downloads.
/// Its parts are category ids (their own settings), [categorySettings] and [checkProgress].
class Shelf extends ChangeNotifier with Store {
  static const version = 1;

  final JsonFile? file;
  Shelf([this.file]);

  List<ShelfCategory> categories = [];
  Map<String, ShelfEntry> entries = {};

  /// Its sort, filter and layout are kept like a category's.
  ShelfCategory all = ShelfCategory(allId, 'All');
  static const allId = 'all';

  /// Downloads › Saved: everything on disk, in the library or not.
  ShelfCategory saved = ShelfCategory(savedId, 'Saved');
  static const savedId = 'saved';

  List<ShelfUpdate> updates = [];
  static const maxUpdates = 2000;

  /// Last check, and last time Updates was opened.
  DateTime? lastCheck, lastSeen;

  /// When the running or last check started.
  DateTime? checkStarted;

  /// Downloaded series removed from the library with their files kept, so checks don't re-add them.
  Set<String> leftOut = {};

  /// For auto-download.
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

  Future<void> load() async {
    if (await file?.readAs(_parse) case (final j, final e)) {
      _read(j, e);
      for (final x in e) {
        _fromFile[x.gallery] = true;
      }
    }
  }

  // Galleries as the file has them: a changed title gets a new Gallery.
  final _fromFile = Expando<bool>();

  // The titles are made on another isolate for a big library.
  static (Object?, List<ShelfEntry>) _parse(Object? j) => j is Map
      ? (j, [for (final e in j['entries'] is List ? j['entries'] as List : const []) ?ShelfEntry.fromJson(e)])
      : throw const FormatException('Not an object');

  void _read(Object? j, [List<ShelfEntry>? parsed]) {
    if (j is! Map) return;
    categories = [
      for (final c in j['categories'] is List ? j['categories'] as List : const [])
        if (ShelfCategory.fromJson(c) case final x? when x.id != allId && x.id != savedId) x,
    ];
    all = ShelfCategory.fromJson(j['all']) ?? ShelfCategory(allId, 'All');
    saved = ShelfCategory.fromJson(j['saved']) ?? ShelfCategory(savedId, 'Saved');
    updates = [for (final u in j['updates'] is List ? j['updates'] as List : const []) ?ShelfUpdate.fromJson(u)];
    lastCheck = DateTime.tryParse('${j['lastCheck']}');
    lastSeen = DateTime.tryParse('${j['lastSeen']}');
    leftOut = {for (final k in j['leftOut'] is List ? j['leftOut'] as List : const []) if (k is String) k};
    final known = {for (final c in categories) c.id};
    entries = {};
    for (final x in parsed ?? _parse(j).$2) {
      x.categories.removeWhere((c) => !known.contains(c));
      entries[x.key] = x;
    }
  }

  Map<String, dynamic> toJson() => {..._head(), 'entries': [for (final e in entries.values) e.toJson()]};

  /// What [toJson] gives, with each title's JSON kept from the last save.
  RawJson _encoded() {
    final head = jsonEncode(_head());
    final parts = ['${head.substring(0, head.length - 1)},"entries":['];
    var first = true;
    for (final e in entries.values) {
      if (!first) parts.add(',');
      first = false;
      parts.add(_entryJson(e));
    }
    return RawJson.parts(parts..add(']}'));
  }

  /// The first save would encode every title, so that's done beforehand: the galleries on
  /// another isolate from the file, given to those still as the file has them.
  Future<void> warmSave() {
    final w = _warm();
    file?.waitFor = w.catchError((Object _) {});
    return w;
  }

  Future<void> _warm() async {
    final encoded = await file?.readAs(_encodeGalleries) ?? const [];
    await inSlices(encoded, (x) {
      final g = entries[x.$1]?.gallery;
      if (g != null && _fromFile[g] == true) keepEncodedGallery(g, x.$2);
    });
    await inSlices(entries.values.toList(), _entryJson);
  }

  static List<(String, String)> _encodeGalleries(Object? j) => [for (final e in _parse(j).$2) (e.key, encodedGallery(e.gallery))];

  // Kept between saves while the entry's gallery, categories and check time stay the same.
  final _json = Expando<(Gallery, String, String)>();

  String _entryJson(ShelfEntry e) {
    final tail = '${e.categories.isEmpty ? '' : ',"categories":${jsonEncode(e.categories)}'}${e.checked == null ? '' : ',"checked":${e.checked}'}';
    if (_json[e] case (final g, final c, final text) when identical(g, e.gallery) && c == tail) return text;
    final text = '{"gallery":${encodedGallery(e.gallery)},"added":"${e.added.toIso8601String()}"$tail}';
    _json[e] = (e.gallery, tail, text);
    return text;
  }

  Map<String, dynamic> _head() => {
        'version': version,
        'all': all.toJson(),
        'saved': saved.toJson(),
        'categories': [for (final c in categories) c.toJson()],
        if (updates.isNotEmpty) 'updates': [for (final u in updates) u.toJson()],
        if (lastCheck != null) 'lastCheck': lastCheck!.toIso8601String(),
        if (lastSeen != null) 'lastSeen': lastSeen!.toIso8601String(),
        if (leftOut.isNotEmpty) 'leftOut': leftOut.toList(),
      };

  void _save() {
    file?.schedule(_encoded);
    notifyListeners();
  }

  bool contains(Gallery g) => entries.containsKey(g.seriesKey);
  ShelfEntry? operator [](String seriesKey) => entries[seriesKey];

  /// Adds [g]'s series (or [g]), or moves it to [categories] if it's already in.
  void add(Gallery g, {List<String>? categories}) {
    final e = entries[g.seriesKey];
    leftOut.remove(g.seriesKey);
    if (e != null) {
      if (categories != null) e.categories = _known(categories);
      if (_absorb(e, g) || categories != null) _save();
      return;
    }
    entries[g.seriesKey] = ShelfEntry(_summary(g), DateTime.now(), categories: _known(categories ?? const []));
    _save();
  }

  void addAll(Iterable<Gallery> gs, {List<String>? categories}) {
    final now = DateTime.now();
    for (final g in gs) {
      leftOut.remove(g.seriesKey);
      final e = entries[g.seriesKey];
      if (e == null) {
        entries[g.seriesKey] = ShelfEntry(_summary(g), now, categories: _known(categories ?? const []));
      } else if (categories != null) {
        e.categories = {...e.categories, ..._known(categories)}.toList();
      }
    }
    _save();
  }

  /// [filesKept]: stays on disk, and update checks leave it out.
  ShelfEntry? remove(String seriesKey, {bool filesKept = false}) {
    final e = entries.remove(seriesKey);
    if (filesKept) leftOut.add(seriesKey);
    if (e != null || filesKept) _save();
    return e;
  }

  void restore(ShelfEntry e) {
    entries[e.key] = e;
    leftOut.remove(e.key);
    _save();
  }

  /// [to] takes [fromKey]'s place, with its categories and date added. [filesKept]: the old one's
  /// downloads stay on disk and update checks leave them out. Returns what to put back for undo.
  ({ShelfEntry? old, ShelfEntry? there, bool wasLeftOut}) replace(String fromKey, Gallery to, {bool filesKept = false}) {
    final old = entries.remove(fromKey), there = entries[to.seriesKey], wasLeftOut = leftOut.contains(fromKey);
    if (old != null) {
      entries[to.seriesKey] = ShelfEntry(_summary(to), old.added, categories: {...?there?.categories, ...old.categories}.toList());
    }
    if (filesKept) leftOut.add(fromKey);
    leftOut.remove(to.seriesKey);
    _save();
    return (old: old, there: there, wasLeftOut: wasLeftOut);
  }

  void undoReplace(String fromKey, String toKey, ({ShelfEntry? old, ShelfEntry? there, bool wasLeftOut}) r) {
    if (r.there case final t?) {
      entries[toKey] = t;
    } else {
      entries.remove(toKey);
    }
    if (r.old case final o?) entries[fromKey] = o;
    if (!r.wasLeftOut) leftOut.remove(fromKey);
    _save();
  }

  void setCategories(Iterable<String> keys, List<String> ids) {
    final known = _known(ids);
    for (final k in keys) {
      entries[k]?.categories = [...known];
    }
    _save();
  }

  /// Takes in what a source just said about a series in the library.
  void refresh(Gallery g) {
    final e = entries[g.seriesKey];
    if (e != null && _absorb(e, g)) _save();
  }

  /// Whether [e] changed.
  bool _absorb(ShelfEntry e, Gallery g) {
    if (g.chapter.isNotEmpty) return false;
    final next = _summary(g, keep: e.gallery);
    if (_same(next, e.gallery)) return false;
    final known = {for (final c in e.gallery.chapters) c.id};
    final fresh = known.isEmpty ? const <Chapter>[] : [for (final c in next.chapters) if (!known.contains(c.id)) c];
    e.gallery = next;
    if (fresh.isNotEmpty) {
      final now = DateTime.now();
      updates.insertAll(0, [for (final c in fresh.reversed) ShelfUpdate(e.key, c, now)]);
      if (updates.length > maxUpdates) updates.removeRange(maxUpdates, updates.length);
      onNewChapters?.call(e, fresh);
    }
    return true;
  }

  /// Chapters found since Updates was last opened.
  int get unseen {
    final since = lastSeen;
    return since == null ? updates.length : updates.takeWhile((u) => u.at.isAfter(since)).length;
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
  /// Returns how many chapters were new, or null if a check was already running.
  /// [parallel] sources at a time: each runs an extension, and all at once is what made search
  /// lag with many installed.
  Future<int?> checkUpdates(Map<String, Source> sources,
      {Iterable<LibraryItem> downloaded = const [], ShelfCategory? only, int parallel = 12}) async {
    if (checking != null) return null;
    _adopt(sources, downloaded);
    final bySource = <Source, List<ShelfEntry>>{};
    for (final e in entries.values) {
      final s = sources[e.gallery.source];
      // A category the user picked: every series in it, even ones not checked on their own.
      final wanted = only == null || only.id == allId ? checks(e) : e.categories.contains(only.id);
      if (s != null && e.gallery.isSeries && wanted) (bySource[s] ??= []).add(e);
    }
    final total = bySource.values.fold(0, (a, l) => a + l.length);
    var done = 0, found = 0;
    final stop = _check = Stop();
    checkStarted = DateTime.now();
    _progress = (done: 0, total: total);
    Future<void> run(Source s, List<ShelfEntry> l) async {
      final quiet = await stop.step(_unchanged(s, l, stop));
      if (quiet.ids.isNotEmpty) {
        for (final e in l) {
          if (quiet.ids.contains(e.key)) e.checked = quiet.at;
        }
        done += quiet.ids.length;
        _progress = (done: done, total: total);
        file?.schedule(_encoded);
      }
      for (final e in l) {
        if (quiet.ids.contains(e.key)) continue;
        final asked = DateTime.now().millisecondsSinceEpoch;
        try {
          final d = await stop.step(s.latest(e.gallery, stop: stop));
          // Removed from the library while the site answered.
          if (identical(entries[e.key], e)) {
            final before = updates.length;
            final changed = _absorb(e, d);
            e.checked = asked;
            // Nothing a page shows changed with the check time alone.
            changed ? _save() : file?.schedule(_encoded);
            found += updates.length - before;
          }
        } on Stopped {
          rethrow;
        } on Exception {
          // Leave it; the next check tries again.
        }
        done++;
        _progress = (done: done, total: total);
      }
    }

    final pool = Pool(max(parallel, 1));
    try {
      await Future.wait([for (final MapEntry(:key, :value) in bySource.entries) pool.run(() => run(key, value), stop: stop)]);
    } on Stopped {
      // stopCheck: the sources still answering were waited for.
    } finally {
      if (!stop.stopped) lastCheck = DateTime.now();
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
      entries[key] = ShelfEntry(_summary(g), i.added);
      any = true;
    }
    if (any) _save();
  }

  /// [every] is `off`, `start`, or hours.
  bool checkDue(String every, {bool starting = false}) => switch (every) {
        'off' => false,
        'start' => starting,
        _ => lastCheck == null || DateTime.now().difference(lastCheck!) >= Duration(hours: int.tryParse(every) ?? 24),
      };

  static bool _same(Gallery a, Gallery b) => mapEquals(_flat(a), _flat(b));
  static Map<String, Object?> _flat(Gallery g) => {
        ...g.toJson(),
        'tags': g.tags.map((t) => t.key).join('\n'),
        'chapters': [for (final c in g.chapters) '${c.id}\t${c.title}\t${c.number}\t${c.pages}\t${c.language}'].join('\n'),
      };

  /// The series without the chapter, and without a chapter list when the source gave none (a
  /// gallery opened from a search card).
  static Gallery _summary(Gallery g, {Gallery? keep}) {
    final s = g.chapter.isEmpty ? Gallery.fromJson(g.toJson()) : g.series;
    if (s.chapters.isEmpty && keep != null) s.chapters = keep.chapters;
    if (s.thumb.isEmpty && keep != null) s.thumb = keep.thumb;
    return s;
  }

  List<String> _known(List<String> ids) => [for (final id in ids.toSet()) if (categories.any((c) => c.id == id)) id];

  ShelfCategory? category(String id) => switch (id) {
        allId => all,
        savedId => saved,
        _ => categories.where((c) => c.id == id).firstOrNull,
      };

  ShelfCategory addCategory(String name) {
    final used = {allId, savedId, for (final c in categories) c.id};
    var n = categories.length + 1;
    while (used.contains('c$n')) {
      n++;
    }
    final c = ShelfCategory('c$n', name.trim());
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
      e.categories.remove(id);
    }
    _save();
  }

  /// Saves sort, display and filter after they were changed in place.
  /// For a category's own settings (sort, filter, layout, checks, imports). Tells [categorySettings]
  /// only: nothing worked out from the titles, nor the other categories' rows, changes.
  void categoryChanged(ShelfCategory c) {
    file?.schedule(_encoded);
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
          entries[g.seriesKey] = ShelfEntry(_summary(g), now, categories: [if (into != allId) into]);
        } else if (into != allId && !e.categories.contains(into)) {
          e.categories.add(into);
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

  /// Replaces everything with an export; files on disk aren't touched.
  void import(Object? j) {
    if (j is! Map || j['entries'] is! List) throw FormatException(tr('Not a library file'));
    _read(j);
    _save();
  }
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
  return [for (final e in shelf.entries.values) LibraryTitle(e.key, entry: e, item: saved[e.key])];
}

/// Downloads › Saved: everything on disk, with its library entry if any.
List<LibraryTitle> savedTitles(Shelf shelf, Library disk) => [
      for (final MapEntry(:key, :value) in _bySeries(disk).entries) LibraryTitle(key, entry: shelf.entries[key], item: value),
    ];

List<LibraryItem> notInLibrary(Shelf shelf, Library disk) =>
    [for (final MapEntry(:key, :value) in _bySeries(disk).entries) if (!shelf.entries.containsKey(key)) value];

int libraryCount(Shelf shelf) => shelf.entries.length;

/// Unread chapters among those [filter] shows; null when the chapters aren't known. A title
/// without chapters counts as one. [finished] takes a chapter id ('' for a title without chapters)
/// and its page count, and is null when nothing of the series was read (see [History.finishedIn]).
int? unreadIn(LibraryTitle t, {required bool Function(String chapter, int pages)? finished, required ChapterFilter filter}) {
  final g = t.gallery;
  if (!g.isSeries) return finished != null && finished('', g.pages) ? 0 : 1;
  final listed = g.chapters.isNotEmpty ? g.chapters : [for (final c in t.item?.chapters ?? const <LibraryItem>[]) c.gallery.asChapter];
  if (listed.isEmpty) return null;
  final saved = {for (final c in t.item?.chapters ?? const <LibraryItem>[]) c.gallery.chapter};
  bool read(Chapter c) => finished != null && finished(c.id, c.pages);
  return pickChapters(listed, filter, (c) => c, isRead: read, isSaved: (c) => saved.contains(c.id)).where((c) => !read(c)).length;
}

