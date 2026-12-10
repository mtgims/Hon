import 'dart:async';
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
import 'store.dart';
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
}

class History extends ChangeNotifier with Generation {
  final JsonFile file;
  final Settings settings;
  History(this.file, this.settings);
  Map<String, HistoryEntry> entries = {};

  Future<void> load() async {
    final j = await file.read();
    if (j is! List) return;
    for (final e in j) {
      final g = Gallery.fromJson((e['gallery'] as Map).cast<String, dynamic>());
      entries[g.key] = HistoryEntry(g, (e['page'] as num).toInt(),
          DateTime.tryParse('${e['at']}') ?? DateTime(2000), marked: e['marked'] == true, hidden: e['hidden'] == true);
    }
  }

  void _save({bool notify = true}) {
    file.schedule(() => [
          for (final e in entries.values)
            {
              'gallery': e.gallery.toJson(),
              'page': e.page,
              'at': e.at.toIso8601String(),
              if (e.marked) 'marked': true,
              if (e.hidden) 'hidden': true,
            }
        ]);
    if (notify) notifyListeners();
  }

  /// [quiet] is for page turns: saved, but listeners only hear at [settle], so turning a page
  /// doesn't rebuild everything showing progress.
  void record(Gallery g, int page, {bool quiet = false}) {
    if (!settings.b('priv.history')) return;
    final known = entries.containsKey(g.key);
    entries[g.key] = HistoryEntry(g, page, DateTime.now());
    if (quiet && known) {
      _quiet = true;
      _save(notify: false);
    } else {
      _save();
    }
  }

  bool _quiet = false;

  /// Read to the last page, or marked read.
  bool finished(Gallery g) => finishedKey(g.key, g.pages);

  /// [pages] is used when the reading didn't record a page count.
  bool finishedKey(String key, int pages) {
    final h = entries[key];
    if (h == null) return false;
    final n = h.gallery.pages > 0 ? h.gallery.pages : pages;
    return h.marked || (n > 0 && h.page >= n - 1);
  }

  void settle() {
    if (!_quiet) return;
    _quiet = false;
    notifyListeners();
  }

  /// Ones being read move to their last page; the rest get a mark. Nothing is kept while
  /// history is off.
  void markRead(Iterable<Gallery> galleries) {
    if (!settings.b('priv.history')) return;
    final now = DateTime.now();
    for (final g in galleries) {
      final e = entries[g.key];
      if (e == null) {
        entries[g.key] = HistoryEntry(g, g.pages > 0 ? g.pages - 1 : 0, now, marked: true);
        continue;
      }
      final pages = e.gallery.pages > 0 ? e.gallery.pages : g.pages;
      if (pages > 0) {
        e.page = pages - 1;
      } else {
        e.marked = true;
      }
    }
    _save();
  }

  /// Read and marked chapters become unread.
  void markUnread(Iterable<String> keys) {
    var changed = false;
    for (final k in keys) {
      changed = entries.remove(k) != null || changed;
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
      entries[e.gallery.key] = e;
    }
    if (before.isNotEmpty) _save();
    return before;
  }

  void putBack(Map<String, HistoryEntry?> before) {
    for (final MapEntry(:key, :value) in before.entries) {
      if (value == null) {
        entries.remove(key);
      } else {
        entries[key] = value;
      }
    }
    if (before.isNotEmpty) _save();
  }

  HistoryEntry? remove(String key) {
    final e = entries.remove(key);
    _save();
    return e;
  }

  void restore(HistoryEntry e) {
    entries[e.gallery.key] = e;
    _save();
  }

  void clear() {
    entries.clear();
    _save();
  }

  /// Newest first, without hand marks.
  List<HistoryEntry> get sorted => entries.values.where((e) => !e.marked && !e.hidden).toList()..sort((a, b) => b.at.compareTo(a.at));

  /// One per series (or gallery): the chapter read last.
  List<HistoryEntry> get latest {
    final seen = <String>{};
    return [for (final e in sorted) if (seen.add(e.gallery.seriesKey)) e];
  }

  /// Takes a series (or gallery) off the list, keeping what was read. Returns what to [unhide].
  List<String> hide(String seriesKey) {
    final keys = [
      for (final e in entries.values)
        if (e.gallery.seriesKey == seriesKey && !e.hidden && !e.marked) e.gallery.key
    ];
    for (final k in keys) {
      entries[k]!.hidden = true;
    }
    if (keys.isNotEmpty) _save();
    return keys;
  }

  void unhide(List<String> keys) {
    for (final k in keys) {
      entries[k]?.hidden = false;
    }
    _save();
  }
}

/// For thumbnails and streamed pages.
class ImageCacheDisk {
  final Directory dir;
  final Net net;
  final Settings settings;
  ImageCacheDisk(this.dir, this.net, this.settings);
  final _inflight = <String, Future<Uint8List>>{};

  File _f(String key) => File(p.join(dir.path, sha1.convert(key.codeUnits).toString()));

  /// [key] stays stable when the URL doesn't (some sites sign image URLs that expire). [fix]
  /// turns the download into the picture to keep (see [Source.fixPage]).
  Future<Uint8List> get(String key, Future<Uri> Function(int attempt) url, {Future<Uint8List> Function(Uri, Uint8List)? fix}) =>
      _inflight[key] ??= _get(key, url, fix).whenComplete(() {
        _inflight.remove(key);
      });

  Future<Uint8List> _get(String key, Future<Uri> Function(int) url, Future<Uint8List> Function(Uri, Uint8List)? fix) async {
    final f = _f(key), disk = settings.i('net.cacheMb') > 0;
    if (disk && await f.exists()) return f.readAsBytes();
    for (var attempt = 0;; attempt++) {
      try {
        final u = await url(attempt);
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

  static Future<App> create({String? dataDir, String? libraryDir, Secrets? secrets, bool persist = true}) async {
    final portable = dataDir == null ? portableDir(Platform.resolvedExecutable) : null;
    final data = dataDir ?? portable ?? (await getApplicationSupportDirectory()).path;
    final cache = dataDir ?? (portable != null ? p.join(portable, 'cache') : (await getApplicationCacheDirectory()).path);
    final lib = libraryDir ?? (portable != null ? p.join(portable, 'Library') : defaultLibrary((await _docs()).path));
    await _private(data);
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
    await history.load();
    final shelf = Shelf(jf('library.json'));
    await shelf.load();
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

  /// Downloads nobody was asked about (favorites sync) only join the library when the user
  /// chose Always.
  void keepDownload(Gallery g) {
    if (settings.s('dl.addToLibrary') == 'always' && !shelf.contains(g)) shelf.add(g);
  }

  Future<void> start() async {
    if (Platform.isAndroid && settings.b('dl.nomedia') && await Directory(root).exists()) {
      await markNoMedia(root, true);
    }
    await library.scan();
    if (!settings.downloadsMoved) {
      settings.downloadsMoved = true;
      shelf.movedDownloads = notInLibrary(shelf, library).length;
    }
    await downloads.load();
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
      shelf.checkUpdates(sources, downloaded: settings.b('upd.downloaded') ? library.items : const [], only: only);

  Future<void> flush() async {
    await settings.flush();
    await history.file.flush();
    await shelf.file?.flush();
    await downloads.file?.flush();
    await extensions.flush();
  }
}
