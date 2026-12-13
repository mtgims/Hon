import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:extension_engine/extension_engine.dart' show FileStorage, MemoryStorage;

import '../extensions/extensions.dart';
import '../sources/source.dart';
import 'downloads.dart';
import 'library.dart';
import 'models.dart';
import 'cronet.dart';
import 'net.dart';
import 'secrets.dart';
import 'settings.dart';
import 'shelf.dart';
import 'l10n.dart' show tr;
import 'store.dart';
import 'telemetry.dart';
import 'updates.dart';
import 'chapter_filter.dart';
import 'generation.dart';

late App app;

class HistoryEntry {
  final Gallery gallery;
  int page;
  DateTime at;

  /// Marked read by hand: counts as read, but History doesn't list it.
  bool marked;

  /// Removed from History's list; its progress still counts. Reading it again lists it again.
  bool hidden;
  HistoryEntry(this.gallery, this.page, this.at, {this.marked = false, this.hidden = false});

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

class History extends ChangeNotifier with Generation {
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
          DateTime.tryParse('${e['at']}') ?? DateTime(2000), marked: e['marked'] == true, hidden: e['hidden'] == true);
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

  /// Changes when anything read in that series does, so its unread count is kept until then.
  Object versionOf(String seriesKey) => (_epoch, _versions[seriesKey] ?? 0);
  int _epoch = 0;
  final _versions = <String, int>{};

  void _touch(HistoryEntry? e) {
    if (e == null) return;
    _versions.update(e.gallery.seriesKey, (v) => v + 1, ifAbsent: () => 1);
    e
      .._full = null
      .._slim = null;
  }

  // Each entry's JSON is kept between saves (on the entry): a big history is tens of thousands
  // of entries, saved after every page turn.

  static String _entryJson(HistoryEntry e, String gallery) =>
      '{"gallery":$gallery,"page":${e.page},"at":"${e.at.toIso8601String()}"${e.marked ? ',"marked":true' : ''}${e.hidden ? ',"hidden":true' : ''}}';

  /// The first save would encode every entry, so that's done beforehand: from the file on
  /// another isolate, then given to the entries that didn't change since.
  Future<void> warmSave() {
    final w = _warm();
    file.waitFor = w.catchError((Object _) {});
    return w;
  }

  Future<void> _warm() async {
    final epoch = _epoch, versions = Map.of(_versions);
    final encoded = await file.readAs(_encodeAll);
    Telemetry.log('mark', {'name': 'warmHistory.arrived', 'n': encoded?.length});
    if (encoded == null || epoch != _epoch) return;
    await inSlices(encoded, (x) {
      final (key, full, json) = x;
      final e = entries[key];
      if (e == null || _versions[e.gallery.seriesKey] != versions[e.gallery.seriesKey]) return;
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

  void _save({bool notify = true}) {
    file.schedule(_encoded);
    if (notify) notifyListeners();
  }

  // A big history is megabytes, rewritten whole: not once per page turned.
  static const _whileReading = Duration(seconds: 20);

  /// [quiet] is for page turns: saved, but listeners only hear at [settle], so turning a page
  /// doesn't rebuild everything showing progress.
  void record(Gallery g, int page, {bool quiet = false}) {
    if (!settings.b('priv.history')) return;
    final known = entries.containsKey(g.key);
    _put(HistoryEntry(g, page, DateTime.now()));
    if (quiet && known) {
      _quiet = true;
      file.schedule(_encoded, after: _whileReading);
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

  /// Read to the last page, or marked read.
  bool finished(Gallery g) => finishedKey(g.key, g.pages);

  /// [pages] is used when the reading didn't record a page count.
  bool finishedKey(String key, int pages) => _finished(entries[key], pages);

  /// [finishedKey] for the series' chapters by id ('' for a title without chapters); null when
  /// nothing of it was read. Looking chapters up within their series spares a key per chapter.
  bool Function(String chapter, int pages)? finishedIn(String seriesKey) {
    final r = _series[seriesKey];
    return r == null ? null : (chapter, pages) => _finished(r.chapters[chapter], pages);
  }

  static bool _finished(HistoryEntry? h, int pages) {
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
        e.page = pages - 1;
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
    _epoch++;
    _save();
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

/// An image nobody waits for any more.
class NotWanted implements Exception {
  const NotWanted();
}

/// For thumbnails and streamed pages.
class ImageCacheDisk {
  final Directory dir;
  final Net net;
  final Settings settings;
  ImageCacheDisk(this.dir, this.net, this.settings);
  // Each with whether any of its callers still wants it.
  final _inflight = <String, ({Future<Uint8List> bytes, List<bool Function()> wanted})>{};

  File _f(String key) => File(p.join(dir.path, sha1.convert(key.codeUnits).toString()));

  /// [key] stays stable when the URL doesn't (some sites sign image URLs that expire). [fix]
  /// turns the download into the picture to keep (see [Source.fixPage]). Once no caller is
  /// [wanted] any more (the reader closed), nothing more is asked of the site: it fails with
  /// [NotWanted].
  Future<Uint8List> get(String key, Future<Uri> Function(int attempt) url,
      {Future<Uint8List> Function(Uri, Uint8List)? fix, bool Function()? wanted}) {
    final w = wanted ?? () => true;
    if (_inflight[key] case final going?) {
      going.wanted.add(w);
      return going.bytes;
    }
    final all = [w];
    final bytes = _get(key, url, fix, () => all.any((w) => w())).whenComplete(() => _inflight.remove(key));
    _inflight[key] = (bytes: bytes, wanted: all);
    return bytes;
  }

  Future<Uint8List> _get(String key, Future<Uri> Function(int) url, Future<Uint8List> Function(Uri, Uint8List)? fix,
      bool Function() wanted) async {
    final f = _f(key), disk = settings.i('net.cacheMb') > 0;
    if (disk && await f.exists()) return f.readAsBytes();
    for (var attempt = 0;; attempt++) {
      try {
        if (!wanted()) throw const NotWanted();
        final u = await url(attempt);
        if (!wanted()) throw const NotWanted();
        final r = await net.get(u);
        if (r.status >= 400 || r.bytes.isEmpty) throw NetException('Image error ${r.status}');
        final bytes = fix == null ? r.bytes : await fix(u, r.bytes);
        if (disk) {
          await dir.create(recursive: true);
          final tmp = File('${f.path}.part');
          await tmp.writeAsBytes(bytes);
          await tmp.rename(f.path);
        }
        return bytes;
      } on NetException {
        if (attempt >= 2) rethrow;
      }
    }
  }

  Future<void> trim() async {
    if (!await dir.exists()) return;
    final files = <(File, FileStat)>[];
    var total = 0;
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final s = await e.stat();
      total += s.size;
      files.add((e, s));
    }
    files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    final max = settings.i('net.cacheMb') * 1024 * 1024;
    for (final (f, s) in files) {
      if (total <= max) break;
      try {
        await f.delete();
        total -= s.size;
      } on FileSystemException {
        continue;
      }
    }
  }

  Future<void> clear() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}

class App {
  final Settings settings;
  final Secrets secrets;
  final Net net;
  final Map<String, Source> sources;
  final Library library;
  final Shelf shelf;
  final Downloads downloads;
  final History history;
  final ImageCacheDisk images;
  final Extensions extensions;
  final String defaultRoot;

  /// Longest rate-limit wait right now, Hon's own or an extension's.
  Duration get waiting => [net.waiting, for (final s in sources.values) s.waiting].reduce((a, b) => a > b ? a : b);
  late Updater updates;
  Timer? _updateTimer;

  /// False in tests: nothing is written, and first-start questions aren't asked.
  var persist = true;

  App._(this.settings, this.secrets, this.net, this.sources, this.library, this.shelf, this.downloads,
      this.history, this.images, this.extensions, this.defaultRoot);

  String get root {
    final d = settings.s('dl.dir').trim();
    return d.isEmpty ? defaultRoot : d;
  }

  /// Hon Test only: a library.json or history.json pushed to files/seed/ replaces its own (the
  /// first one kept as .bak), to try a big library on a phone; an empty files/seed/restore puts
  /// the kept ones back.
  static Future<void> _seed(String data, String lib) async {
    final restore = File(p.join(p.dirname(lib), 'seed', 'restore'));
    if (await restore.exists()) {
      for (final n in ['library.json', 'history.json']) {
        final bak = File(p.join(data, '$n.bak'));
        if (await bak.exists()) await bak.rename(p.join(data, n));
      }
      await restore.delete();
    }
    for (final n in ['library.json', 'history.json']) {
      final f = File(p.join(p.dirname(lib), 'seed', n));
      if (!await f.exists()) continue;
      final to = File(p.join(data, n)), bak = File('${to.path}.bak');
      if (await to.exists() && !await bak.exists()) await to.rename(bak.path);
      await f.copy(to.path);
      await f.delete();
    }
  }

  static Future<App> create({String? dataDir, String? libraryDir, Secrets? secrets, bool persist = true}) async {
    final portable = dataDir == null ? portableDir(Platform.resolvedExecutable) : null;
    final data = dataDir ?? portable ?? (await getApplicationSupportDirectory()).path;
    final cache = dataDir ?? (portable != null ? p.join(portable, 'cache') : (await getApplicationCacheDirectory()).path);
    final lib = libraryDir ?? (portable != null ? p.join(portable, 'Library') : defaultLibrary((await _docs()).path));
    await _private(data);
    if (Updater.testApp && persist) await _seed(data, lib);
    JsonFile jf(String n) => JsonFile(p.join(data, n), persist: persist);

    final settings = Settings(jf('settings.json'));
    await settings.load();
    settings.ensureBrowser();
    var browser = settings.s('net.browser');
    settings.addListener(() {
      settings.ensureBrowser(before: browser); // "Another, at random" or a reset
      browser = settings.s('net.browser');
    });
    final sec = secrets ?? Secrets();
    await sec.load();
    final net = Net();
    void applyNet() {
      final proxy = settings.s('net.proxy').trim();
      final platform = platformTransport(settings.b('net.cronet'));
      if (proxy != net.proxy || platform != net.platform) net.reset();
      net
        ..proxy = proxy
        ..platform = platform
        ..userAgent = settings.agentFor('net.ua')
        ..timeout = Duration(seconds: settings.i('net.timeout'));
    }

    applyNet();
    settings.addListener(applyNet);

    final sources = <String, Source>{};
    late App a;
    final library = Library(() => a.root);
    if (persist) unawaited(Library.dropOldCaches(cache));
    final downloads = Downloads(net, settings, library, sources, jf('downloads.json'))..workRoot = p.join(cache, 'downloads');
    final history = History(jf('history.json'), settings);
    final shelf = Shelf(jf('library.json'));
    await Future.wait([history.load(), shelf.load()]);
    final images = ImageCacheDisk(Directory(p.join(cache, 'images')), net, settings);
    final extDir = Directory(p.join(data, 'extensions'));
    final extensions = Extensions(extDir, sec, settings, sources,
        file: JsonFile(p.join(data, 'extensions.json'), persist: persist, away: true),
        storage: persist ? FileStorage(Directory(p.join(extDir.path, 'data'))) : MemoryStorage());
    await extensions.load();
    net.authHeaders = extensions.headersFor;
    var extNet = (settings.agentFor('ext.ua'), settings.s('net.proxy'), settings.b('net.cronet'));
    settings.addListener(() {
      final now = (settings.agentFor('ext.ua'), settings.s('net.proxy'), settings.b('net.cronet'));
      if (now == extNet) return;
      extNet = now;
      unawaited(extensions.reconfigure());
    });
    a = App._(settings, sec, net, sources, library, shelf, downloads, history, images, extensions, lib)..persist = persist;
    if (Platform.isAndroid && persist) {
      var media = (a.root, settings.b('dl.nomedia'));
      settings.addListener(() {
        final now = (a.root, settings.b('dl.nomedia'));
        if (now == media) return;
        media = now;
        unawaited(markNoMedia(now.$1, now.$2));
      });
      downloads.beforeWrite = () => markNoMedia(a.root, settings.b('dl.nomedia'));
    }
    shelf.onNewChapters = (e, fresh) {
      if (!shelf.autoDownloads(e)) return;
      final s = e.gallery;
      for (final c in pickChapters(fresh, settings.chapterFilterFor(s.key), (c) => c,
          isRead: (c) => history.finished(s.chapterOf(c)), isSaved: (c) => library.byKey.containsKey(s.chapterOf(c).key))) {
        downloads.add(s.chapterOf(c));
      }
    };
    downloads.chaptersToGet = (s) => pickChapters(s.chapters, settings.chapterFilterFor(s.key), (c) => c,
        isRead: (c) => history.finished(s.chapterOf(c)), isSaved: (c) => library.byKey.containsKey(s.chapterOf(c).key));
    final exe = Platform.resolvedExecutable, image = Platform.environment['APPIMAGE'] ?? '';
    List<String> keep() => [a.root, data, cache];
    final UpdateTarget? target = switch (Platform.operatingSystem) {
      _ when !updatesBuilt || !persist => null,
      'linux' when image.isNotEmpty => AppImageTarget(image),
      'linux' => LinuxTarget(exe, keep: keep),
      'windows' when portable != null => WindowsZipTarget(exe, keep: keep),
      'windows' => WindowsSetupTarget(exe, cache),
      'android' => AndroidTarget(cache),
      'ios' => IosTarget(),
      _ => null,
    };
    a.updates = Updater(net, settings, target, beforeExit: a.flush);
    return a;
  }

  /// Owner-only on Unix: history and settings are private.
  static Future<void> _private(String dir) async {
    if (!Platform.isLinux && !Platform.isMacOS) return;
    try {
      await Directory(dir).create(recursive: true);
      await Process.run('chmod', ['700', dir]);
    } on Exception {
      return;
    }
  }

  /// The portable Windows build keeps settings, cache and library next to the program. The
  /// installer build is told apart by its uninstaller.
  @visibleForTesting
  static String? portableDir(String exe, {bool? windows, bool built = updatesBuilt}) {
    if (!(windows ?? Platform.isWindows) || !built) return null;
    final dir = p.dirname(exe);
    if (File(p.join(dir, 'unins000.exe')).existsSync()) return null;
    return p.join(dir, portableData);
  }

  @visibleForTesting
  static String defaultLibrary(String docs) => p.join(docs, 'Hon');

  static Future<Directory> _docs() async {
    if (Platform.isAndroid) {
      return await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory();
    }
    return getApplicationDocumentsDirectory();
  }

  Future<void> _load() async {
    if (Platform.isAndroid && settings.b('dl.nomedia') && await Directory(root).exists()) {
      await markNoMedia(root, true);
    }
    await library.scan();
    if (!settings.downloadsMoved) {
      settings.downloadsMoved = true;
      shelf.movedDownloads = notInLibrary(shelf, library).length;
    }
    await downloads.load();
  }

  /// Downloads nobody was asked about (favorites sync) only join the library when the user
  /// chose Always.
  void keepDownload(Gallery g) {
    if (settings.s('dl.addToLibrary') == 'always' && !shelf.contains(g)) shelf.add(g);
  }

  Future<void> start() async {
    final loaded = _load();
    if (history.file.persist) {
      // After the scan, one after the other. History's saves wait for both from the start: one
      // made meanwhile (a chapter opened while the library is scanned) would encode every entry
      // on the UI thread.
      history.file.waitFor = loaded
          .then((_) => Telemetry.span('warmShelf', shelf.warmSave))
          .catchError((Object _) {})
          .then((_) => Telemetry.span('warmHistory', history.warmSave))
          .catchError((Object _) {});
    }
    await loaded;
    unawaited(images.trim());
    unawaited(shelf.pullImports(sources));
    void checkIfDue({bool starting = false}) {
      if (shelf.checkDue(settings.s('upd.every'), starting: starting)) unawaited(checkUpdates());
    }

    checkIfDue(starting: true);
    _updateTimer ??= Timer.periodic(const Duration(minutes: 30), (_) => checkIfDue());
    if (settings.b('dl.syncFavs')) {
      for (final s in sources.values.where((s) => s.signedIn && s.hasFavorites)) {
        unawaited(downloads.syncFavorites(s, onQueued: keepDownload).then((_) {}, onError: (_) {}));
      }
    }
  }

  /// The library or only [only], plus downloaded series when the user wants those.
  Future<int?> checkUpdates({ShelfCategory? only}) =>
      shelf.checkUpdates(sources,
          downloaded: settings.b('upd.downloaded') ? library.items : const [], only: only, parallel: settings.d('upd.parallel').round());

  /// The files Hon keeps its state in, each with what it holds in the user's words.
  List<(String, JsonFile)> get stores => [
        if (settings.store case final f?) (tr('your settings'), f),
        if (shelf.file case final f?) (tr('your library'), f),
        (tr('your history'), history.file),
        if (downloads.file case final f?) (tr('your download list'), f),
        (tr('your extensions'), extensions.file),
      ];

  /// Each file on its own, so one that fails doesn't keep the rest from being saved. What failed
  /// stays in its [JsonFile.error] and is tried again.
  Future<void> flush() async {
    try {
      await extensions.flush();
    } catch (_) {
      // In extensions.file.error.
    }
    for (final (_, f) in stores) {
      try {
        await f.flush();
      } catch (_) {
        // In f.error.
      }
    }
  }

  /// Something the user changed that no file holds yet.
  bool get unsaved => stores.any((s) => s.$2.unsaved);
}
