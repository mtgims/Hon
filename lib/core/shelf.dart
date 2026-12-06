import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'chapter_filter.dart';
import 'generation.dart';
import 'library.dart';
import 'models.dart';
import 'store.dart';

/// A site's favorites that a category takes in: once, or again on every start ([keep]).
class ShelfImport {
  final String source, folder;
  bool keep;
  ShelfImport(this.source, {this.folder = '', this.keep = false});

  Map<String, dynamic> toJson() => {'source': source, if (folder.isNotEmpty) 'folder': folder, if (keep) 'keep': true};

  static ShelfImport? fromJson(Object? j) => j is Map && j['source'] is String
      ? ShelfImport(j['source'] as String, folder: j['folder'] is String ? j['folder'] as String : '', keep: j['keep'] == true)
      : null;
}

/// A category of the library, with how it lists its titles.
class ShelfCategory {
  final String id;
  String name;

  /// `added`, `read`, `title`, `artist` or `unread`.
  String sort;

  /// A `grid.layout` choice, or empty for the app's.
  String display;

  /// Filter keys (`unread`, `downloaded`, `source`, `language`) to their values.
  Map<String, Object?> filter;

  /// Site favorites pulled in again on every start.
  List<ShelfImport> imports;

  /// Its series are checked for new chapters; new ones are downloaded when [autoDownload].
  bool check, autoDownload;

  ShelfCategory(this.id, this.name,
      {this.sort = 'added', this.display = '', Map<String, Object?>? filter, List<ShelfImport>? imports, this.check = true, this.autoDownload = false})
      : filter = filter ?? {},
        imports = imports ?? [];

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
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

/// A chapter that appeared in a series of the library.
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

/// A title the user keeps in the library: what is needed to show it and, for a series, the
/// chapters its source listed the last time it was opened.
class ShelfEntry {
  Gallery gallery;
  final DateTime added;
  List<String> categories;
  ShelfEntry(this.gallery, this.added, {List<String>? categories}) : categories = categories ?? [];

  String get key => gallery.seriesKey;

  Map<String, dynamic> toJson() => {
        'gallery': gallery.toJson(),
        'added': added.toIso8601String(),
        if (categories.isNotEmpty) 'categories': categories,
      };

  static ShelfEntry? fromJson(Object? j) {
    if (j is! Map || j['gallery'] is! Map) return null;
    final g = Gallery.fromJson((j['gallery'] as Map).cast<String, dynamic>());
    if (g.id.isEmpty) return null;
    return ShelfEntry(g, DateTime.tryParse('${j['added']}') ?? DateTime(2000),
        categories: [for (final c in j['categories'] is List ? j['categories'] as List : const []) if (c is String) c]);
  }
}

/// One title as a list shows it: kept in the library, saved on disk, or both.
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

/// The user's own list of titles, apart from site accounts and downloads (`library.json`).
class Shelf extends ChangeNotifier with Generation {
  static const version = 1;

  final JsonFile? file;
  Shelf([this.file]);

  List<ShelfCategory> categories = [];
  Map<String, ShelfEntry> entries = {};

  /// Everything in the library; its sort, filter and layout are kept like a category's.
  ShelfCategory all = ShelfCategory(allId, 'All');
  static const allId = 'all';

  /// Downloads › Saved: everything on disk, in the library or not; listed like a category.
  ShelfCategory saved = ShelfCategory(savedId, 'Saved');
  static const savedId = 'saved';

  /// New chapters found, newest first.
  List<ShelfUpdate> updates = [];
  static const maxUpdates = 2000;

  /// When the library was last checked, and when Updates was last looked at.
  DateTime? lastCheck, lastSeen;

  /// Downloaded series removed from the library with their files kept: a check doesn't add
  /// them back.
  Set<String> leftOut = {};

  /// Told about chapters that just appeared in a series (auto-download).
  void Function(ShelfEntry e, List<Chapter> fresh)? onNewChapters;

  /// Downloads that left the library when it stopped listing everything on disk, to tell the
  /// user once; 0 once they've seen it.
  int get movedDownloads => _moved;
  set movedDownloads(int n) {
    _moved = n;
    notifyListeners();
  }

  int _moved = 0;

  /// A check running: how far it got.
  ({int done, int total})? checking;
  bool _stop = false;

  Future<void> load() async => _read(await file?.read());

  void _read(Object? j) {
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
    for (final e in j['entries'] is List ? j['entries'] as List : const []) {
      final x = ShelfEntry.fromJson(e);
      if (x == null) continue;
      x.categories.removeWhere((c) => !known.contains(c));
      entries[x.key] = x;
    }
  }

  Map<String, dynamic> toJson() => {
        'version': version,
        'all': all.toJson(),
        'saved': saved.toJson(),
        'categories': [for (final c in categories) c.toJson()],
        'entries': [for (final e in entries.values) e.toJson()],
        if (updates.isNotEmpty) 'updates': [for (final u in updates) u.toJson()],
        if (lastCheck != null) 'lastCheck': lastCheck!.toIso8601String(),
        if (lastSeen != null) 'lastSeen': lastSeen!.toIso8601String(),
        if (leftOut.isNotEmpty) 'leftOut': leftOut.toList(),
      };

  void _save() {
    file?.schedule(toJson);
    notifyListeners();
  }

  bool contains(Gallery g) => entries.containsKey(g.seriesKey);
  ShelfEntry? operator [](String seriesKey) => entries[seriesKey];

  /// Adds [g]'s series (or [g] itself), or moves it to [categories] when it is already in.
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

  /// [filesKept]: the title stays on disk, and checks for new chapters leave it out.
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

  void setCategories(Iterable<String> keys, List<String> ids) {
    final known = _known(ids);
    for (final k in keys) {
      entries[k]?.categories = [...known];
    }
    _save();
  }

  /// Takes what a source just said about a series the library holds: title, cover, chapters.
  void refresh(Gallery g) {
    final e = entries[g.seriesKey];
    if (e != null && _absorb(e, g)) _save();
  }

  /// True when [e] changed.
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

  /// Chapters found since Updates was last looked at.
  int get unseen {
    final since = lastSeen;
    return since == null ? updates.length : updates.takeWhile((u) => u.at.isAfter(since)).length;
  }

  void markSeen() {
    if (unseen == 0 && lastSeen != null) return;
    lastSeen = DateTime.now();
    _save();
  }

  /// Whether [e] is in a category that gets checked (All for titles without one).
  bool checks(ShelfEntry e) => e.categories.isEmpty ? all.check : e.categories.any((id) => category(id)?.check ?? false);

  /// Whether new chapters of [e] are downloaded by themselves.
  bool autoDownloads(ShelfEntry e) =>
      e.categories.isEmpty ? all.autoDownload : e.categories.any((id) => category(id)?.autoDownload ?? false);

  /// Asks each source again for the series the library checks, and records new chapters.
  /// Titles of one source go one after another (their site's limits), sources side by side.
  /// Series in [downloaded] that the library doesn't keep yet join it first (in All), unless
  /// they were removed with their files kept.
  /// Returns how many chapters were new; null when a check was already running.
  Future<int?> checkUpdates(Map<String, Source> sources, {Iterable<LibraryItem> downloaded = const [], ShelfCategory? only}) async {
    if (checking != null) return null;
    _adopt(sources, downloaded);
    final bySource = <Source, List<ShelfEntry>>{};
    for (final e in entries.values) {
      final s = sources[e.gallery.source];
      // One category the user asked for: every series in it, whether or not it is checked on its own.
      final wanted = only == null || only.id == allId ? checks(e) : e.categories.contains(only.id);
      if (s != null && e.gallery.isSeries && wanted) (bySource[s] ??= []).add(e);
    }
    final total = bySource.values.fold(0, (a, l) => a + l.length);
    var done = 0, found = 0;
    _stop = false;
    checking = (done: 0, total: total);
    notifyListeners();
    Future<void> run(Source s, List<ShelfEntry> l) async {
      for (final e in l) {
        if (_stop) return;
        try {
          final d = await s.detail(e.gallery);
          // Removed from the library, or stopped, while the site answered.
          if (!_stop && identical(entries[e.key], e)) {
            final before = updates.length;
            if (_absorb(e, d)) file?.schedule(toJson);
            found += updates.length - before;
          }
        } on Exception {
          // That series stays as it was; the next check tries again.
        }
        done++;
        checking = (done: done, total: total);
        notifyListeners();
      }
    }

    try {
      await Future.wait([for (final MapEntry(:key, :value) in bySource.entries) run(key, value)]);
    } finally {
      if (!_stop) lastCheck = DateTime.now();
      checking = null;
      _save();
    }
    return found;
  }

  void stopCheck() => _stop = true;

  void _adopt(Map<String, Source> sources, Iterable<LibraryItem> downloaded) {
    if (!all.check) return;
    var any = false;
    for (final i in downloaded) {
      final g = i.gallery, key = g.seriesKey;
      if (!i.isSeries || !sources.containsKey(g.source) || entries.containsKey(key) || leftOut.contains(key)) continue;
      // Its info.json lists the chapters there were when it was saved, so newer ones show as new.
      entries[key] = ShelfEntry(_summary(g), i.added);
      any = true;
    }
    if (any) _save();
  }

  /// Whether a check is due by [every] (`off`, `start`, or hours).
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

  /// What the library keeps of [g]: the series without the chapter, and without a chapter list
  /// when the source gave none (a gallery opened from a search card).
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

  /// Titles stay in the library; they just leave the category.
  void deleteCategory(String id) {
    categories.removeWhere((c) => c.id == id);
    for (final e in entries.values) {
      e.categories.remove(id);
    }
    _save();
  }

  /// Saves the category's way of listing (sort, display, filter) after it was changed in place.
  void changed(ShelfCategory c) => _save();

  /// Adds [s]'s favorites (one [folder], or all) to category [into], page by page. Titles
  /// already in the library join the category; nothing is removed on either side. With
  /// [untilKnown], it stops at the first page that brings nothing new (favorites list newest
  /// first). Stops when [cancelled] says so or the category was deleted meanwhile.
  Future<({int seen, int added})> importFavorites(Source s, String into,
      {String folder = '', bool untilKnown = false, bool Function()? cancelled, void Function(int seen, int added)? onProgress}) async {
    var seen = 0, added = 0;
    String? cursor;
    do {
      final r = await s.favorites(cursor: cursor, folder: folder);
      if ((cancelled?.call() ?? false) || category(into) == null) break;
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

  /// Pulls every import marked to keep going, for the sources signed in.
  Future<void> pullImports(Map<String, Source> sources) async {
    for (final c in [all, ...categories]) {
      for (final i in [...c.imports.where((i) => i.keep)]) {
        final s = sources[i.source];
        if (s == null || !s.signedIn || !s.hasFavorites) continue;
        try {
          await importFavorites(s, c.id, folder: i.folder, untilKnown: true, cancelled: () => !c.imports.contains(i) || !i.keep);
        } on Exception {
          // Offline or signed out: next start.
        }
      }
    }
  }

  /// Replaces everything with an export; nothing on disk changes.
  void import(Object? j) {
    if (j is! Map || j['entries'] is! List) throw const FormatException('Not a library file');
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

/// The library: the titles the user added, with their files when they are saved too.
List<LibraryTitle> libraryTitles(Shelf shelf, Library disk) {
  final saved = _bySeries(disk);
  return [for (final e in shelf.entries.values) LibraryTitle(e.key, entry: e, item: saved[e.key])];
}

/// Downloads › Saved: everything on disk, with its library entry when it has one.
List<LibraryTitle> savedTitles(Shelf shelf, Library disk) => [
      for (final MapEntry(:key, :value) in _bySeries(disk).entries) LibraryTitle(key, entry: shelf.entries[key], item: value),
    ];

/// Saved titles the library doesn't keep.
List<LibraryItem> notInLibrary(Shelf shelf, Library disk) =>
    [for (final MapEntry(:key, :value) in _bySeries(disk).entries) if (!shelf.entries.containsKey(key)) value];

/// How many titles the library lists.
int libraryCount(Shelf shelf) => shelf.entries.length;

/// Chapters of [t] not read yet, among the ones [filter] shows; null when the library doesn't
/// know its chapters. A title without chapters counts as one. [finished] takes a key and the
/// page count the library knows (see [History.finishedKey]).
int? unreadIn(LibraryTitle t, {required bool Function(String key, int pages) finished, required ChapterFilter filter}) {
  final g = t.gallery;
  if (!g.isSeries) return finished(g.key, g.pages) ? 0 : 1;
  final listed = g.chapters.isNotEmpty ? g.chapters : [for (final c in t.item?.chapters ?? const <LibraryItem>[]) c.gallery.asChapter];
  if (listed.isEmpty) return null;
  final saved = {for (final c in t.item?.chapters ?? const <LibraryItem>[]) c.gallery.chapter};
  bool read(Chapter c) => finished('${g.seriesKey}#${c.id}', c.pages);
  return pickChapters(listed, filter, (c) => c, isRead: read, isSaved: (c) => saved.contains(c.id)).where((c) => !read(c)).length;
}
