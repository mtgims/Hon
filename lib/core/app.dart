import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'package:extension_engine/extension_engine.dart' show Awake, ExtensionHome, FileStorage, MemoryStorage;

import '../extensions/extensions.dart';
import '../extensions/synced.dart';
import '../extensions/web_pages.dart';
import '../sources/source.dart';
import 'blacklist.dart' show BlAction;
import 'deletions.dart' show Deletion;
import 'device_sync.dart';
import 'downloads.dart';
import 'earlier_settings.dart';
import 'large_covers.dart';
import 'library.dart';
import 'library_folder.dart';
import 'library_writes.dart';
import 'linked_covers.dart';
import 'linked_folders.dart';
import 'local_import.dart';
import 'models.dart';
import 'mihon_backup.dart' show mihonPrefix, mihonUrl;
import 'mihon_import.dart';
import 'net.dart';
import 'reading_now.dart';
import 'secrets.dart';
import 'settings.dart';
import 'shelf.dart';
import 'l10n.dart' show tr;
import 'store.dart';
import 'telemetry.dart';
import 'updates.dart';
import 'chapter_filter.dart';
import 'auto_backup.dart';
import 'backup.dart';
import 'chapter_lists.dart';
import 'library_index.dart';
import 'library_move.dart';
import 'library_rows.dart';
import 'db.dart';
import 'hon_db.dart';
import 'history.dart';
import 'image_cache.dart';
import 'copies.dart';
import 'cover_colors.dart';
import 'catalogue.dart';
import 'catalogue_covers.dart';
import 'read_ahead.dart';
import 'reading_mode.dart';
import 'reading_on.dart';
import 'series.dart';
import 'summaries.dart';
import 'work.dart';

export 'chapter_lists.dart';
export 'history.dart';
export 'library_folder.dart';
export 'library_rows.dart';
export 'image_cache.dart';

late App app;

/// Where the system keeps an app's files: its own, its cache, and the documents folder the
/// library goes in by default.
/// [inbox]: where a phone's file picker puts its copies.
typedef SystemFolders = ({String data, String cache, String documents, String inbox});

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
  late final largeCovers = LargeCovers(images, shelf, sources);
  late final CatalogueCovers catalogueCovers;
  final Extensions extensions;

  /// Longest rate-limit or Retry-After wait right now, for any source.
  Duration get waiting => [Duration.zero, for (final s in sources.values) s.waiting].reduce((a, b) => a > b ? a : b);
  late Updater updates;
  late final chapters = ChapterLists(library, history, settings, downloads, sources);
  late final Summaries summaries;
  late final readingNow = ReadingNow(shelf, library, history, chapters, summaries, settings);
  late final libraryRows = LibraryRows(shelf, library, history, summaries, settings, sources);

  /// While library.json and history.json are brought into hon.db, on the first start after it.
  final bringingIn = ValueNotifier(false);

  /// Done when [bringingIn] is over.
  Future<void> broughtIn = Future.value();

  Future<void> _bringIn() async {
    try {
      await Telemetry.span('bringIn', () async {
        await history.bringIn();
        await shelf.bringIn();
      });
    } on Object {
      // What couldn't be read is set aside and told by the save banner.
    }
    await history.reload();
    await shelf.reload();
    await linked.load();
    await summaries.load();
    bringingIn.value = false;
  }
  late final series = SeriesPages(shelf);
  late final readingOn = ReadingOn(chapters, series, shelf, library, settings, sources);
  late final ReadAhead readAhead;
  late final copies = Copies(sources, settings, series, net);

  /// Library titles compared on other sources, until the user is done with them.
  final libraryMove = ValueNotifier<LibraryMove?>(null);

  /// Finds [titles]' best copies, with those of a move already going on. [leave]: on another
  /// source than their own.
  LibraryMove moveLibrary(Iterable<Gallery> titles, {bool leave = false, Home Function(Gallery)? home}) {
    final m = libraryMove.value ??
        LibraryMove(
            copies: copies, shelf: shelf, history: history, settings: settings,
            filesKept: (key) => chapters.savedSeries(key) != null,
            onMoved: mihonImport.followed,
            batch: persist ? const Duration(milliseconds: 100) : Duration.zero);
    m.add(titles, leave: leave, home: home);
    unawaited(m.search());
    return libraryMove.value = m;
  }

  /// Imported titles not on a source yet.
  List<Gallery> get imported => [for (final e in shelf.entries.values) if (e.gallery.source.startsWith(mihonPrefix)) e.gallery];

  /// Puts them on the user's sources, the site each was read on first ([MovingTitle.home]).
  void findImported([Iterable<Gallery>? titles]) {
    final all = titles ?? imported;
    if (all.isEmpty || sources.isEmpty) return;
    moveLibrary(all, leave: true, home: (g) {
      final name = siteKey('${extensions.looksOf(g.source)['name'] ?? ''}');
      final id = name.isEmpty ? null : sources.values.where((s) => siteKey(s.name) == name).firstOrNull?.id;
      final at = id == null ? null : extensions.pageAt(id, mihonUrl(g.id));
      return (source: id, page: at == null ? null : Gallery(source: at.source, id: at.id, title: g.title, url: at.url, kind: g.kind));
    });
  }

  Future<MihonResult> importMihon(MihonLook l) async {
    final r = await mihonImport.bringIn(l);
    findImported();
    return r;
  }

  Future<int> undoMihon() async {
    final m = libraryMove.value;
    if (m != null && m.hasImported) {
      await m.halt();
      endMove();
    }
    return mihonImport.undo();
  }

  void endMove() {
    final m = libraryMove.value;
    libraryMove.value = null;
    m?.dispose();
  }

  /// The user's own files into the library.
  late final EarlierSettings earlierSettings;
  late final LocalImport localImport;

  /// Folders whose titles are read where they are.
  late final LinkedFolders linked;
  late final mihonImport = MihonImport(shelf, history, settings, nameSources: extensions.nameMissing);

  late final Backups backups;
  late final DeviceSync sync;
  late final AutoBackup autoBackup = AutoBackup(backups, settings, library: () => root, home: Platform.isIOS ? p.join(p.dirname(folder.own), 'Backups') : '');

  /// Puts [l] back, in the place of what's here or with [add] joined to it.
  Future<List<NotInstalled>> restoreBackup(BackupLook l, {required bool add}) async {
    await _haltMove();
    return backups.restore(l, add: add);
  }

  Future<void> undoRestore(BeforeRestore to) async {
    await _haltMove();
    await backups.goBack(to);
  }

  // It would go on moving titles that aren't there any more.
  Future<void> _haltMove() async {
    final m = libraryMove.value;
    if (m == null) return;
    await m.halt();
    endMove();
  }

  /// The app's cache folder; empty when nothing is written.
  String cacheDir = '';

  late final catalogueCache = DayCache(persist && cacheDir.isNotEmpty ? Directory(p.join(cacheDir, 'catalogue')) : null);
  /// Covers fetched and decoded at once: a fling asks for dozens, and each one's download and
  /// decode takes a CPU the screen needs. The newest asked for are the ones on screen.
  final covers = Pool(3, newestFirst: true);

  /// Each cover's colour, for title pages that take theirs from it.
  late final coverColors = CoverColors(file: persist && cacheDir.isNotEmpty ? File(p.join(cacheDir, 'cover-colors.json')) : null);

  late final Catalogue catalogue = testCatalogue?.call(net) ?? MangaBaka(netFetch(net), cache: catalogueCache);

  /// Tests put a catalogue that answers from memory or from a made-up site here: the default
  /// suites never reach MangaBaka.
  @visibleForTesting
  static Catalogue Function(Net net)? testCatalogue;
  Timer? _updateTimer;

  /// False in tests: nothing is written, and first-start questions aren't asked.
  var persist = true;

  WebPages get web => _web;
  WebPages _web = const NoWebPages();

  /// Sign-in pages, browser checks and `host.browser.run` open in [pages] from now on.
  void useWeb(WebPages pages, {BrowserChecks Function(WebPages pages)? checks}) {
    _web = pages;
    final c = checks?.call(pages) ?? BrowserChecks(pages);
    extensions
      ..browserCheck = ((name, url, cookies, {required show, required person, required plain, required onScreen}) =>
          c.pass(name, url, cookies, show: show, openWhenNeeded: settings.s('ext.checkShow') == 'open', person: person, plain: plain, onScreen: onScreen))
      ..hurryCheck = c.hurry
      ..browserRun = c.run;
  }

  App._(this.settings, this.secrets, this.net, this.sources, this.library, this.shelf, this.downloads,
      this.history, this.images, this.extensions);

  late final LibraryFolder folder;
  String get root => folder.path;

  /// Hon Test only: a library.json or history.json pushed to files/seed/ replaces its own (the
  /// first one kept as .bak), to try a big library on a phone; an empty files/seed/restore puts
  /// the kept ones back. Both are brought in again from the JSON files then there: hon.db is
  /// removed, with what changed since it was made.
  static Future<void> _seed(String data, String lib) async {
    final restore = File(p.join(p.dirname(lib), 'seed', 'restore'));
    if (await restore.exists()) {
      for (final n in ['library.json', 'history.json']) {
        final bak = File(p.join(data, '$n.bak'));
        if (await bak.exists()) await bak.rename(p.join(data, n));
      }
      await _dropDb(data);
      await restore.delete();
    }
    for (final n in ['library.json', 'history.json']) {
      final f = File(p.join(p.dirname(lib), 'seed', n));
      if (!await f.exists()) continue;
      final to = File(p.join(data, n)), bak = File('${to.path}.bak');
      if (await to.exists() && !await bak.exists()) await to.rename(bak.path);
      await f.copy(to.path);
      await f.delete();
      await _dropDb(data);
    }
  }

  static Future<void> _dropDb(String data) async {
    for (final end in ['', '-wal', '-shm', '.bak']) {
      final f = File(p.join(data, 'hon.db$end'));
      if (await f.exists()) await f.delete();
    }
  }

  /// [folders]: where the system keeps Hon's files, asked only when [dataDir] or [libraryDir] is
  /// left out and Hon isn't portable. [storage]: where Hon has to ask for the library's folder.
  static Future<App> create(
      {String? dataDir,
      String? libraryDir,
      Secrets? secrets,
      bool persist = true,
      PlatformClient platformTransport = dartClient,
      Future<ExtensionHome?> Function()? extensionHome,
      Future<SystemFolders> Function()? folders,
      SharedStorage? storage}) async {
    Db? db;
    try {
      return await _create((d) => db = d,
          dataDir: dataDir, libraryDir: libraryDir, secrets: secrets, persist: persist, platformTransport: platformTransport, extensionHome: extensionHome, folders: folders, storage: storage);
    } on Object {
      // Nothing holds on to it: Hon can be started again.
      await db?.close().then((_) {}, onError: (Object _) {});
      rethrow;
    }
  }

  static Future<App> _create(void Function(Db) opened,
      {required String? dataDir,
      required String? libraryDir,
      required Secrets? secrets,
      required bool persist,
      required PlatformClient platformTransport,
      required Future<ExtensionHome?> Function()? extensionHome,
      required Future<SystemFolders> Function()? folders,
      required SharedStorage? storage}) async {
    final portable = dataDir == null ? portableDir(Platform.resolvedExecutable) : null;
    SystemFolders? found;
    Future<SystemFolders> system() async => found ??= await (folders ?? (throw StateError('App.create needs its folders')))();
    final data = dataDir ?? portable ?? (await system()).data;
    final cache = dataDir ?? (portable != null ? p.join(portable, 'cache') : (await system()).cache);
    final lib = libraryDir ?? (portable != null ? p.join(portable, 'Library') : defaultLibrary((await system()).documents));
    await _private(data);
    if (Updater.testApp && persist) await _seed(data, lib);
    JsonFile jf(String n) => JsonFile(p.join(data, n), persist: persist);

    final settings = Settings(jf('settings.json'));
    await settings.load();
    final earlier = EarlierSettings(settings, jf('settings-earlier.json'));
    await earlier.load();
    settings.ensureBrowser();
    var browser = settings.s('net.browser');
    settings.addListener(() {
      settings.ensureBrowser(before: browser); // "Another, at random" or a reset
      browser = settings.s('net.browser');
    });
    final sec = secrets ?? Secrets();
    await sec.load();
    final net = Net();
    // Until the extensions' shared client runs, then theirs: one engine for all of Hon.
    var client = platformTransport;
    void applyNet() {
      final proxy = settings.s('net.proxy').trim();
      final platform = client(settings.b('net.cronet'));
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
    final library = Library(() => a.root, rest: () => a.folder.rest, 
        writes: LibraryWrites(persist ? File(p.join(cache, 'unfinished-writes')) : null),
        index: persist ? LibraryIndex(p.join(cache, 'library-index.db')) : null);
    if (persist) unawaited(Library.dropOldCaches(cache));
    final downloads = Downloads(net, settings, library, sources, jf('downloads.json'))..workRoot = p.join(cache, 'downloads');
    final db = persist ? await Db.open(p.join(data, 'hon.db'), honSchema) : Db.memory(honSchema);
    opened(db);
    final history = History(db, settings, json: p.join(data, 'history.json'));
    final shelf = Shelf(db: db, json: p.join(data, 'library.json'));
    shelf.savedIn = (key) => {for (final c in library.byKey[key]?.chapters ?? const <LibraryItem>[]) c.gallery.chapter};
    shelf.onRelisted = history.reread;
    shelf.hides = (g) => settings.verdict(g, 'updates').action == BlAction.hide;
    shelf.filterOf = settings.chapterFilterFor;
    Listenable.merge([for (final k in const [...Settings.filterParts, Settings.chapterPart]) settings.part(k)]).addListener(shelf.refilter);
    // The first start after hon.db came in (or after an older Hon wrote the JSON files): the app
    // opens meanwhile, empty, and fills in when they're in.
    final bringIn = await history.toBringIn() || await shelf.toBringIn();
    if (!bringIn) {
      await history.load();
      await shelf.load();
    }
    final images = ImageCacheDisk(Directory(p.join(cache, 'images')), net, settings);
    shelf.onCover = (from, to) => unawaited(images.moved(from, to).then((_) {}, onError: (_) {}));
    final extDir = Directory(p.join(data, 'extensions'));
    final extensions = Extensions(extDir, sec, settings, sources, platform: platformTransport, openHome: extensionHome,
        file: JsonFile(p.join(data, 'extensions.json'), persist: persist, away: true),
        checksFile: JsonFile(p.join(data, 'browser-checks.json'), persist: persist),
        storage: persist ? FileStorage(Directory(p.join(extDir.path, 'data'))) : MemoryStorage(),
        indexes: persist && cache.isNotEmpty ? Directory(p.join(cache, 'repos')) : null);
    extensions.onClientChanged = () {
      client = extensions.client;
      applyNet();
    };
    settings.adultSource = extensions.isAdult;
    await extensions.load();
    net.authHeaders = extensions.headersFor;
    net.gate = extensions;
    var extNet = (settings.agentFor('ext.ua'), settings.s('net.proxy'), settings.b('net.cronet'));
    settings.addListener(() {
      final now = (settings.agentFor('ext.ua'), settings.s('net.proxy'), settings.b('net.cronet'));
      if (now == extNet) return;
      extNet = now;
      unawaited(extensions.reconfigure());
    });
    a = App._(settings, sec, net, sources, library, shelf, downloads, history, images, extensions)
      ..persist = persist
      ..earlierSettings = earlier
      ..cacheDir = cache;
    a.folder = LibraryFolder(settings, library, own: lib, storage: storage);
    a.localImport = LocalImport(library, shelf, settings, dataDir == null && portable == null ? (await system()).inbox : p.join(cache, 'import'));
    a.linked = LinkedFolders(db, library.index ?? (cache.isEmpty ? null : LibraryIndex(p.join(cache, 'library-index.db'))), shelf, library,
        covers: cache.isEmpty ? null : LinkedCovers(Directory(p.join(cache, 'linked-covers'))), home: a.folder);
    library
      ..mayOpen = a.folder.mayOpen
      ..named = a.folder.named;
    settings.keepsFolder = storage != null;
    a.readAhead = ReadAhead(settings, shelf, library, history, a.chapters, a.readingOn, downloads, jf('ahead.json'));
    await a.readAhead.load();
    a.summaries = Summaries(db, shelf, history, settings, library);
    a.backups = Backups(shelf, history, a.summaries, settings, extensions,
        dir: persist ? Directory(p.join(data, 'before-restore')) : null, version: () => a.updates.current);
    a.catalogueCovers = CatalogueCovers(() => a.catalogue, images, shelf, settings, a.largeCovers, jf('covers.json'));
    await a.catalogueCovers.load();
    // Read while the rest starts.
    a.coverColors;
    a.sync = DeviceSync(shelf: shelf, history: history, settings: settings, secrets: sec, net: net, backups: a.backups, file: jf('sync.json'), extensions: SyncedExtensionsOf(extensions, settings));
    history.onCleared = () => unawaited(a.backups.forgetHistory().then((_) {}, onError: (Object _) {}));
    if (bringIn) {
      a.bringingIn.value = true;
      a.broughtIn = a._bringIn();
    } else {
      await a.linked.load();
      await a.summaries.load();
    }
    if (Platform.isAndroid && persist) {
      var media = (a.root, settings.b('dl.nomedia'));
      settings.addListener(() {
        final now = (a.root, settings.b('dl.nomedia'));
        if (now == media) return;
        media = now;
        unawaited(markNoMedia(now.$1, now.$2));
      });
      library.writes.prepare = () => markNoMedia(a.root, settings.b('dl.nomedia'));
    }
    shelf.onNewChapters = (e, fresh) async {
      final own = settings.downloadsFor(e.key);
      if (own == 'never' || own == null && !shelf.autoDownloads(e)) return;
      final s = e.gallery;
      await a.openSeries(s.seriesKey);
      for (final c in pickChapters(fresh, settings.chapterFilterFor(s.key), (c) => c,
          isRead: (c) => history.finished(s.chapterOf(c)), isSaved: (c) => library.byKey.containsKey(s.chapterOf(c).key))) {
        final g = s.chapterOf(c);
        a.readAhead.leave(g.key);
        downloads.add(g, auto: true);
      }
    };
    downloads
      ..deleted = ((key) => !settings.b('dl.syncDeleted') && shelf.deleted.contains(key))
      ..onWanted = ((key) {
        shelf.wanted(key);
        a.readAhead.leave(key);
      })
      ..readPage = (g, i, from) => images.readPage(g, i, from, by: sources[g.source]?.codeId);
    extensions.onLetIn = downloads.tryAgain;
    downloads.onSeries = (src, asked, answer) async {
      if (identical(await shelf.hear(asked, answer), answer)) return;
      throw SourceException(shelf.doubtOf(asked.seriesKey)?.says(src.name) ?? '', code: 'doubt', source: src.id);
    };
    downloads.chaptersToGet = (s) async {
      await a.openSeries(s.seriesKey);
      return pickChapters(s.chapters, settings.chapterFilterFor(s.key), (c) => c,
          isRead: (c) => history.finished(s.chapterOf(c)), isOpened: (c) => history.of(s.chapterOf(c)) != null, isSaved: (c) => library.byKey.containsKey(s.chapterOf(c).key));
    };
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
  static String? portableDir(String exe, {bool? windows, bool built = updatesBuilt}) {
    if (!(windows ?? Platform.isWindows) || !built) return null;
    final dir = p.dirname(exe);
    if (File(p.join(dir, 'unins000.exe')).existsSync()) return null;
    return p.join(dir, portableData);
  }

  @visibleForTesting
  static String defaultLibrary(String docs) => p.join(docs, 'Hon');

  Future<void> _load() async {
    unawaited(catalogueCache.trim());
    if (Platform.isAndroid && settings.b('dl.nomedia') && await Directory(root).exists()) {
      await markNoMedia(root, true);
    }
    await library.writes.tidy();
    await localImport.emptyInbox();
    await library.scan();
    unawaited(broughtIn.then((_) => linked.checkAll()).then((_) {}, onError: (Object _) {}));
    if (!settings.downloadsMoved) {
      settings.downloadsMoved = true;
      shelf.movedDownloads = notInLibrary(shelf, library).length;
    }
    await downloads.load();
  }

  /// Reads the library's folder again, and the linked ones.
  Future<void> rescan() => Future.wait([library.rescan(), linked.checkAll()]);

  /// Done when what's needed to read [seriesKey] is here: its readings, and its files' chapters.
  Future<void> openSeries(String seriesKey) => Future.wait([history.loadSeries(seriesKey), library.open(seriesKey)]);

  /// Deletes the files of [items], which can be undone for a moment. A title of the user's own
  /// leaves the library with its last file: no site has it to download again. [removed]: taken out
  /// of the library with them, and back with them.
  Deletion deleteFiles(Iterable<LibraryItem> items, {List<ShelfEntry> removed = const []}) {
    final left = {for (final e in removed) e.key: e};
    for (final it in items) {
      readAhead.leave(it.gallery.key);
    }
    final d = library.deletions.start(items, onDeleted: (it) {
      if (!(sources[it.gallery.source]?.hasFavorites ?? false)) return;
      // Asked for again meanwhile, it isn't one the user did away with.
      bool wanted(Gallery g) => switch (downloads.taskFor(g)?.status) { null || DlStatus.done => false, _ => true };
      shelf.noteDeleted([for (final g in [it.gallery, for (final c in it.chapters) c.gallery]) if (!wanted(g)) g.key]);
    }, onBack: (its) {
      for (final key in {for (final it in its) it.gallery.seriesKey}) {
        if (left.remove(key) case final e? when !shelf.entries.containsKey(key)) shelf.restore(e);
      }
    });
    for (final it in d.items) {
      final key = it.gallery.seriesKey;
      if (it.gallery.source == 'local' && !library.byKey.containsKey(key)) {
        if (shelf.remove(key) case final e?) left[key] = e;
      }
    }
    return d;
  }

  /// Before Hon may be closed: what the user deleted is deleted, and everything is saved.
  Future<void> leave() async {
    final deleted = library.deletions.now();
    await flush();
    if (deleted == null) return;
    await Awake.within(deleted, const Duration(seconds: 10), onTimeout: () {});
    await flush();
  }

  /// Downloads nobody was asked about (favorites sync) only join the library when the user
  /// chose Always.
  void keepDownload(Gallery g) {
    if (settings.s('dl.addToLibrary') == 'always' && !shelf.contains(g)) shelf.add(g);
  }

  /// The covers of the library stay: a site can be out of reach when they're needed again.
  Future<void> _trimImages() async {
    // A library that couldn't be read looks empty.
    if (shelf.db.unreadable != null) return;
    catalogueCovers.tidy();
    await images.trim(keep: [for (final e in shelf.entries.values) ...[e.gallery.thumb, if (e.gallery.cover.isNotEmpty) e.gallery.cover], ...catalogueCovers.inLibrary]);
  }

  Future<void> start() async {
    await _load();
    unawaited(broughtIn.then((_) => _trimImages()));
    unawaited(shelf.pullImports(sources));
    void checkIfDue({bool starting = false}) {
      if (shelf.checkDue(settings.s('upd.every'), starting: starting)) unawaited(checkUpdates());
    }

    unawaited(broughtIn.then((_) => sync.start()));
    checkIfDue(starting: true);
    _updateTimer ??= Timer.periodic(const Duration(minutes: 30), (_) {
      checkIfDue();
      unawaited(autoBackup.saveIfDue());
    });
    // What changed since the last start is there from the last one, so it can wait for the first pages.
    Timer(const Duration(minutes: 1), () => unawaited(autoBackup.saveIfDue()));
    if (settings.b('dl.syncFavs')) {
      final pool = Pool(Copies.sourcesAtOnce);
      for (final s in sources.values.where((s) => s.signedIn && s.hasFavorites)) {
        unawaited(pool.run(() => downloads.syncFavorites(s, auto: true, onQueued: keepDownload)).then((_) {}, onError: (_) {}));
      }
    }
  }

  /// The library or only [only], plus downloaded series when the user wants those.
  /// [keys]: only these titles.
  Future<int?> checkUpdates({ShelfCategory? only, Set<String>? keys}) =>
      shelf.checkUpdates(sources,
          downloaded: settings.b('upd.downloaded') ? library.items : const [], only: only, keys: keys, parallel: Copies.sourcesAtOnce);

  /// The files Hon keeps its state in, each with what it holds in the user's words.
  List<(String, Saved)> get stores => [
        if (settings.store case final f?) (tr('your settings'), f),
        (tr('your library and history'), history.db),
        if (downloads.file case final f?) (tr('your download list'), f),
        (tr('your download list'), readAhead.file),
        (tr('your extensions'), extensions.file),
        (tr('your settings'), earlierSettings.file),
        if (extensions.checksFile case final f?) (tr('your extensions'), f),
        (tr('your linked devices'), sync.file),
        (tr('your covers'), catalogueCovers.file),
        (tr('your backup'), autoBackup),
      ];

  /// Each file on its own, so one that fails doesn't keep the rest from being saved. What failed
  /// stays in its [JsonFile.error] and is tried again.
  Future<void> flush() async {
    try {
      await extensions.flush();
    } catch (_) {
      // In extensions.file.error.
    }
    // Changes to a series whose readings were still on their way are made first.
    await history.settled();
    for (final (_, f) in stores) {
      try {
        await f.flush();
      } catch (_) {
        // In f.error.
      }
    }
    await coverColors.flush();
    await library.indexed;
  }

  /// Something the user changed that no file holds yet.
  bool get unsaved => stores.any((s) => s.$2.unsaved);
}
