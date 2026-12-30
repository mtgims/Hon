import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:extension_engine/extension_engine.dart' show Awake;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'change.dart';
import 'deletions.dart';
import 'library_folder.dart' show FolderClosed, FolderGone, NotConnected;
import 'library_index.dart';
import 'library_item.dart';
import 'library_scan.dart';
import 'library_writes.dart';
import 'local_pages.dart';
import 'naming.dart';
import 'telemetry.dart';

export 'library_item.dart';

/// Android's media scanner skips folders with a `.nomedia` file, and everything under them.
Future<void> markNoMedia(String root, bool on) async {
  final f = File(p.join(root, '.nomedia'));
  try {
    if (on) {
      if (!await f.exists()) await (await f.create(recursive: true)).writeAsBytes(const []);
    } else if (await f.exists()) {
      await f.delete();
    }
  } on FileSystemException {
    // Can't write there, so gallery apps may list it.
  }
}

/// Why the library's folder can't be reached.
enum Away {
  drive,

  /// Not there, or there and [empty]: a drive's place while it's out, unless the user says it's
  /// meant to be ([Library.startEmpty]).
  missing,
  empty,

  /// The system doesn't let Hon in any more.
  closed;

  static Away? of(FolderAway? how) => switch (how) {
        null => null,
        FolderAway.drive => drive,
        FolderAway.missing => missing,
        FolderAway.empty => empty,
      };
  bool get maybeMeant => this == missing || this == empty;
}

/// The library is the folder on disk. Anything readable dropped in (image folders, CBZ, ZIP)
/// shows up; what's known of it between runs is only an index to start from ([LibraryIndex]). Its parts are series keys (see [partsOf]) and [scanningPart].
class Library extends ChangeNotifier with Store {
  final String Function() root;

  /// Other folders whose titles show too: the library's old ones, while titles are still being
  /// brought from them (lib/core/library_folder.dart).
  final List<String> Function() rest;
  Library(this.root, {this.rest = _none, LibraryWrites? writes, this._index}) : writes = writes ?? LibraryWrites() {
    this.writes.settle = () => deletions.now();
    this.writes.check = () async {
      // Never one begun before: the drive may have gone since.
      if (!await _look()) throw whyAway()!;
    };
  }

  /// How anything is written in [root].
  final LibraryWrites writes;
  final LibraryIndex? _index;
  LibraryIndex? get index => _index;

  /// Completes once the index has what the scans so far read.
  Future<void> get indexed => _index?.idle ?? Future.value();
  static List<String> _none() => const [];

  List<String> get _roots {
    final all = [root(), ...rest()];
    return [for (final x in all) if (!all.any((y) => p.isWithin(y, x))) x];
  }

  List<LibraryItem> items = [];

  /// Paths of titles and chapters being deleted, which [items] leaves out, and [items] with them.
  final _hidden = <String>{};
  List<LibraryItem>? _whole;
  List<LibraryItem> get _known => _whole ?? items;

  late final deletions = Deletions(this);

  /// Leaves [its] out of the library, though their files are there.
  void hide(Iterable<LibraryItem> its) {
    final all = _known;
    _hidden.addAll([for (final i in its) i.path]);
    _put(all);
  }

  void unhide(Iterable<LibraryItem> its) {
    final all = _known;
    _hidden.removeAll([for (final i in its) i.path]);
    _put(all);
  }

  /// [it] without [gone], and null when nothing is left. A new item, not the old one changed: work
  /// cached per item must see the difference.
  static LibraryItem? _without(LibraryItem it, bool Function(String path) gone) {
    if (gone(it.path)) return null;
    if (!it.chapters.any((c) => gone(c.path))) return it;
    final left = [for (final c in it.chapters) if (!gone(c.path)) c];
    if (left.isEmpty) return null;
    final added = left.map((c) => c.added).reduce((a, b) => a.isAfter(b) ? a : b);
    return LibraryItem(it.gallery, it.path, added, art: it.art, chapters: left, stamp: it.stamp);
  }
  Map<String, LibraryItem> byKey = {};

  /// The saved series that holds the chapter [key], if any. Indexed once per change: it's asked
  /// for every card and every selected title.
  LibraryItem? seriesHolding(String key) {
    final at = (items, items.length, generation);
    if (_holdingAt != at) {
      _holdingAt = at;
      _holding = {
        for (final s in [..._linked.values, ...items])
          if (s.isSeries)
            for (final c in s.chapters) c.gallery.key: s,
      };
    }
    return _holding[key];
  }

  /// Titles in the folders Hon only reads, by key, and the chapters of those opened. They're in
  /// [byKey] beside what the library's own folder has, which comes first; never in [items].
  final _linked = <String, LibraryItem>{};
  LibraryItem? linked(String key) => _linked[key];

  /// Loads a linked series' chapters; set by whoever keeps those folders.
  Future<void> Function(String seriesKey)? onOpen;

  /// The small cover kept of a linked title.
  Future<LocalPage?> Function(LibraryItem it)? linkedCover;

  /// Done when [seriesKey]'s saved chapters are in [byKey]: those of a linked series are read when
  /// it's opened.
  Future<void> open(String seriesKey) => _linked.containsKey(seriesKey) ? onOpen?.call(seriesKey) ?? Future.value() : Future.value();

  /// Puts linked titles in by key, in the place of those there; null takes one out.
  void link(Map<String, LibraryItem?> titles) {
    if (titles.isEmpty) return;
    final parts = <String>{};
    for (final MapEntry(:key, value: it) in titles.entries) {
      final was = it == null ? _linked.remove(key) : _linked[key];
      if (it != null) _linked[key] = it;
      parts.add(key);
      for (final c in was?.chapters ?? const <LibraryItem>[]) {
        if (identical(_linked[c.gallery.key], c)) _linked.remove(c.gallery.key);
        if (identical(byKey[c.gallery.key], c)) byKey.remove(c.gallery.key);
      }
      if (was != null && identical(byKey[key], was)) byKey.remove(key);
      for (final c in it?.chapters ?? const <LibraryItem>[]) {
        _linked[c.gallery.key] = c;
        byKey.putIfAbsent(c.gallery.key, () => c);
      }
      if (it != null) byKey.putIfAbsent(key, () => it);
    }
    changed(parts);
  }

  /// Why [root] can't be reached, though titles are known in it; those stay in [items]. Null while
  /// it can.
  Away? get away => _away;
  Away? _away;

  /// The folder that was looked at when it couldn't be reached.
  String _awayAt = '';
  int _looks = 0;
  static const _awayPart = 'away';
  Part get awayPart => part(_awayPart);

  /// Whether the system lets Hon open what's in a folder, and its name within a sentence.
  Future<bool> Function(String path)? mayOpen;
  String Function(String path) named = _same;
  static String _same(String path) => path;

  /// What to say while [root] is [away].
  Exception? whyAway() => switch (away) {
        null => null,
        Away.closed => FolderClosed(named(_awayAt)),
        _ => NotConnected(named(_awayAt)),
      };

  /// Whether [it] can't be opened for that.
  bool isAway(LibraryItem it) => away != null && !it.linked && p.isWithin(_awayAt, it.path);

  void _setAway(Away? now, String at) {
    if (now == _away && (now == null || at == _awayAt)) return;
    _away = now;
    _awayAt = at;
    changed({_awayPart, for (final i in items) ...partsOf(i)});
  }

  /// Looks whether [root] is there; what changed while it was away is read once it's back. Covers
  /// that fail together look once.
  Future<bool> look() => _looking ??= _look().whenComplete(() => _looking = null);
  Future<bool>? _looking;

  Future<bool> _look() async {
    final r = root();
    final Away? now;
    if (!(await mayOpen?.call(r) ?? true)) {
      now = Away.closed;
    } else if (!_known.any((i) => p.isWithin(r, i.path))) {
      now = null;
    } else {
      // A drive that has to wake up takes several seconds; a share that's gone may never answer.
      now = Away.of(await Awake.within(folderAway(r), const Duration(seconds: 30), onTimeout: () => FolderAway.drive));
    }
    if (r != root()) return _look();
    _looks++;
    final back = now == null && _away != null;
    _setAway(now, r);
    if (back) unawaited(scan());
    return now == null;
  }

  /// The user says [root] is meant to be empty: the titles known in it go.
  Future<void> startEmpty() async {
    await Directory(root()).create(recursive: true);
    _emptied = true;
    await scan();
  }

  Object? _holdingAt;
  var _holding = <String, LibraryItem>{};
  /// Apart from the items: a scan starting or ending changes nothing worked out from them.
  bool get scanning => _scanning;
  bool _scanning = false;
  Part get scanningPart => part(_scanningPart);
  static const _scanningPart = 'scanning';

  set _scan(bool on) {
    if (on == _scanning) return;
    _scanning = on;
    changed(const [_scanningPart], quiet: true);
  }

  /// The parts [it] changes: its series, and each chapter's (a chapter saved from another
  /// series' page is looked up by its own).
  static Iterable<String> partsOf(LibraryItem it) => {it.gallery.seriesKey, for (final c in it.chapters) c.gallery.seriesKey};

  Future<void>? _running;

  /// What the next pass reads: those paths, or everything when null.
  Set<String>? _next = {};

  /// The whole library, or with [only] just those paths (a finished download's folder or
  /// archive), keeping the rest as it was. Calls are coalesced: one during a scan adds to the next
  /// pass, and each caller's future completes once its files were seen.
  Future<void> scan({Iterable<String>? only}) {
    final r = root();
    if (only == null || only.any((x) => !p.isWithin(r, x))) {
      _next = null;
    } else if (only.isEmpty) {
      return _running ?? Future.value();
    } else {
      _next?.addAll(only);
    }
    return _running ??= _passes();
  }

  /// As [scan], reading every file again, also those that look the same.
  Future<void> rescan() {
    _fresh = true;
    return scan();
  }

  bool _read = false, _fresh = false, _indexed = false, _emptied = false;

  /// Completes once [items] is what the folder holds: after the first whole scan, and any running.
  Future<void> known() => _read ? _running ?? Future.value() : scan();

  Future<void> _passes() async {
    try {
      _scan = true;
      if (!_indexed) {
        _indexed = true;
        await _fromIndex();
      }
      while (_next == null || _next!.isNotEmpty) {
        final parts = _next;
        _next = {};
        _scan = true;
        await Telemetry.span('scan', () => _scanOnce(parts));
      }
    } finally {
      _scan = false;
      _running = null;
    }
  }

  /// What the last run knew, shown while the folder is compared with it.
  Future<void> _fromIndex() async {
    final index = _index;
    if (index == null || _known.isNotEmpty) return;
    final last = await Telemetry.span('scan.index', () => index.load(_roots));
    if (last.isNotEmpty && _known.isEmpty) _put(last..sort(_newest));
  }

  static int _newest(LibraryItem a, LibraryItem b) {
    final n = b.added.compareTo(a.added);
    return n != 0 ? n : a.path.compareTo(b.path);
  }

  Future<void> _scanOnce(Set<String>? parts) async {
    final fresh = _fresh, emptied = _emptied, own = root(), looks = _looks;
    _fresh = _emptied = false;
    // Android lists a folder it closed to Hon without its files.
    if (!(await mayOpen?.call(own) ?? true)) return _setAway(Away.closed, own);
    final old = <String, LibraryItem>{}, known = <String, Known>{};
    void know(LibraryItem it, String series) {
      old[it.path] = it;
      known[it.path] = (stamp: it.stamp, series: series, chapters: it.isSeries ? it.chapters.length : -1);
    }

    for (final i in _known) {
      know(i, '');
      for (final c in i.chapters) {
        know(c, i.path);
      }
    }
    final ScanResult found;
    try {
      found = await scanFolders(_roots, known, own: own, only: parts?.toList(), fresh: fresh, emptied: emptied);
    } catch (e) {
      // A scan that broke says nothing about the files: what was found last time stays.
      debugPrint('Library scan failed: $e');
      return;
    }
    if (parts == null) _read = true;
    if (looks != _looks) {
      // Looked at while this ran: what the scan saw may be older.
      unawaited(look());
    } else if (own == root()) {
      // Its last title may have been deleted meanwhile.
      _setAway(_known.any((i) => p.isWithin(own, i.path)) ? Away.of(found.away) : null, own);
    }
    unawaited(_index?.save(found.read, found.lost));
    // What didn't change stays the same object, so work cached per item (unread counts, covers)
    // survives a scan after every download.
    LibraryItem keep(LibraryItem it) {
      if (!it.chapters.any((c) => c.unchanged)) return it;
      final chapters = [for (final c in it.chapters) c.unchanged ? old[c.path]! : c];
      sortChapters(chapters, it.gallery);
      return LibraryItem(it.gallery, it.path, it.added, art: it.art, chapters: chapters, stamp: it.stamp);
    }

    _scan = false;
    if (found.changed.isEmpty && !_known.any((i) => found.gone.contains(i.path))) return;
    Telemetry.time('scan.merge', () {
      final again = {...found.gone, for (final i in found.changed) i.path};
      _put([
        for (final i in found.changed) keep(i),
        for (final i in _known) if (!again.contains(i.path)) i,
      ]..sort(_newest));
    }, () => {'items': found.changed.length});
  }

  void _put(List<LibraryItem> all) {
    _whole = _hidden.isEmpty ? null : all;
    final now = _hidden.isEmpty ? all : [for (final i in all) ?_without(i, _hidden.contains)];
    final before = {for (final i in items) i.path: i}, paths = {for (final i in now) i.path};
    final moved = {
      for (final i in now)
        if (!identical(before[i.path], i)) ...{...partsOf(i), if (before[i.path] case final was?) ...partsOf(was)},
      for (final i in items)
        if (!paths.contains(i.path)) ...partsOf(i),
    };
    items = now;
    byKey = {
      for (final i in now) ...{
        for (final c in i.chapters) c.gallery.key: c,
        i.gallery.key: i,
      },
    };
    _linked.forEach((key, it) => byKey.putIfAbsent(key, () => it));
    Telemetry.time('scan.notify', () => changed(moved), () => {'items': now.length, 'parts': moved.length});
  }

  /// In reading order, read in place.
  Future<List<LocalPage>> pages(LibraryItem it) async {
    if (it.isSeries) return const [];
    try {
      return await _pages(it);
    } on FileSystemException catch (e) {
      throw await whyUnread(it.gallery.seriesKey, e);
    }
  }

  /// What to say when a file of [seriesKey] failed with [e].
  Future<Exception> whyUnread(String seriesKey, FileSystemException e) async {
    if (await linkedAway?.call(seriesKey) case final why?) return why;
    if (!_linked.containsKey(seriesKey) && p.isWithin(root(), e.path ?? '') && !await look()) return whyAway()!;
    return e is PathNotFoundException ? FolderGone(e.path ?? '') : e;
  }

  /// Why the folder a title is read in can't be reached now, if it can't.
  Future<Exception?> Function(String seriesKey)? linkedAway;

  Future<List<LocalPage>> _pages(LibraryItem it) async {
    if (it.isArchive) return _inIsolate(archivePages, it.path);
    final files = [
      await for (final e in Directory(it.path).list()) if (e is File && isImage(e.path)) e
    ]..sort((a, b) => naturalCompare(p.basename(a.path), p.basename(b.path)));
    return [for (final f in files) FilePage(f)];
  }

  /// An archive's page 1 was found while scanning, so nothing is opened again. A series uses its
  /// own cover, else its first chapter's.
  /// The cover [cover] last found for each item, so a card built again (after a swipe
  /// between categories) draws it at once instead of blank for a frame.
  final _lastCover = <String, LocalPage?>{};
  LocalPage? lastCover(LibraryItem it) => _lastCover[it.path];

  Future<LocalPage?> cover(LibraryItem it) async => _lastCover[it.path] = await _cover(it);

  Future<LocalPage?> _cover(LibraryItem it) async {
    if (it.linked) return linkedCover?.call(it);
    if (it.art case final art?) return FilePage(art);
    if (it.isSeries) return it.chapters.isEmpty ? null : cover(it.chapters.first);
    if (!it.isArchive) return (await pages(it)).firstOrNull;
    final old = File('${it.path}.cover');
    if (await old.exists()) return FilePage(old);
    return it.first;
  }

  /// Whether [folder] has a cover of its own.
  Future<bool> hasArt(String folder) async {
    try {
      return await Directory(folder).list(followLinks: false).any((e) => e is File && isSeriesArt(e.path));
    } on FileSystemException {
      return false;
    }
  }

  /// Unless it already has one. Returns whether it wrote it. Within the write [w]; without one it's a write of its own.
  Future<bool> saveArt(String folder, List<int> bytes, String url, {TitleWrite? w}) async {
    if (w == null) return writes.title((w) => saveArt(folder, bytes, url, w: w));
    final ext = imageExt(bytes, url);
    if (ext.isEmpty || !_own(folder) || !await Directory(folder).exists() || await hasArt(folder)) return false;
    final tmp = File(p.join(folder, 'cover.part'));
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(p.join(folder, 'cover.$ext'));
    return true;
  }

  /// Whether [path] is in the library's folder, the only place anything is written or deleted.
  bool _own(String path) => _roots.any((r) => p.isWithin(r, path));

  /// Where [path] is in [root]: itself, or for one in a folder of [rest], where it goes when it's brought.
  String placeOf(String path) {
    final from = [root(), ...rest()].where((r) => p.isWithin(r, path)).fold<String?>(null, (a, b) => a == null || b.length > a.length ? b : a);
    return from == null ? path : p.join(root(), p.relative(path, from: from));
  }

  Future<void> delete(LibraryItem it) => writes.title((_) async {
        // It may have moved, or its series got chapters, while this waited its turn.
        final now = _at(it.path) ?? byKey[it.gallery.key];
        if (now != null && !now.linked && _own(now.path)) await _delete(now);
      }, series: it.gallery.seriesKey);

  LibraryItem? _at(String path) {
    for (final i in _known) {
      if (i.path == path) return i;
      for (final c in i.chapters) {
        if (c.path == path) return c;
      }
    }
    return null;
  }

  Future<void> _delete(LibraryItem it) async {
    final parent = _known.where((s) => s.chapters.contains(it)).firstOrNull;
    // Deleting the last chapter deletes the series.
    if (parent != null && parent.chapters.length == 1) return _delete(parent);
    await _deleteFiles(it);
    final gone = {it.path, for (final c in it.chapters) c.path}, all = _known;
    _hidden.removeAll(gone);
    unawaited(_index?.save(const [], gone));
    _put([for (final i in all) ?_without(i, gone.contains)]);
  }

  Future<void> _deleteFiles(LibraryItem it) async {
    if (it.isSeries) {
      for (final c in it.chapters) {
        await _deleteFiles(c);
      }
      final info = File(p.join(it.path, 'info.json'));
      if (await info.exists()) await info.delete();
      if (it.art case final art? when await art.exists()) await art.delete();
      if (await Directory(it.path).list().isEmpty) await Directory(it.path).delete();
    } else if (it.isArchive) {
      for (final f in [it.path, '${it.path}.json', '${it.path}.cover']) {
        if (await File(f).exists()) await File(f).delete();
      }
    } else {
      // Only pages and our metadata, so unrelated files or galleries nested in the folder survive.
      await for (final e in Directory(it.path).list(followLinks: false)) {
        if (e is File && (isImage(e.path) || p.basename(e.path) == 'info.json')) {
          await e.delete();
        }
      }
      if (await Directory(it.path).list().isEmpty) await Directory(it.path).delete();
    }
  }

  /// Older versions unpacked opened archives into the cache; pages are read from the archive now.
  static Future<void> dropOldCaches(String cacheDir) async {
    for (final d in ['unpacked', 'covers']) {
      try {
        await Directory(p.join(cacheDir, d)).delete(recursive: true);
      } on FileSystemException {
        // Missing or busy; nothing reads it any more.
      }
    }
  }
}

Future<T> _inIsolate<T>(T Function(String) f, String arg) => Isolate.run(() => f(arg));

