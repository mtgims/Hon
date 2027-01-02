import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../sources/source.dart';
import 'disk.dart';
import 'image_size.dart';
import 'library.dart';
import 'library_folder.dart' show FolderClosed, NotConnected;
import 'local_pages.dart';
import 'library_writes.dart';
import 'models.dart';
import 'naming.dart';
import 'net.dart';
import 'settings.dart';
import 'store.dart';
import 'unscramble.dart';
import 'work.dart';
import 'change.dart';
import 'l10n.dart';

enum DlStatus { queued, running, paused, failed, done }

class DlTask {
  Gallery gallery;
  DlStatus status;
  int done = 0;
  String error = '';

  /// Hon added it by itself, for a favorite or a category: what the user deleted stays deleted, and
  /// it can wait for Wi-Fi ([Downloads.waitsForWifi]).
  bool auto;

  /// Pages (from 1) the site itself has only in part, saved as they are.
  final cutPages = SplayTreeSet<int>();
  Stop? _run; // the last run's: a stale run can't touch the task once this one is stopped
  DlTask(this.gallery, [this.status = DlStatus.queued, this.auto = false]);
}

/// One self-contained file: the details go inside as info.json.
Future<void> _pack(String src, String to) async {
  final files = Directory(src).listSync().whereType<File>().where((f) => isImage(f.path) || p.basename(f.path) == 'info.json').toList()
    ..sort((a, b) => naturalCompare(a.path, b.path));
  await writeArchive(to, (add) async {
    for (final f in files) {
      final stat = f.statSync();
      await add(ArchiveFile.bytes(p.basename(f.path), readFile(f))
        ..lastModTime = stat.modified.millisecondsSinceEpoch ~/ 1000
        ..mode = stat.mode);
    }
  });
}

Future<void> _packAway(String src, String to) => Isolate.run(() => _pack(src, to));

/// The whole store hears the queue change (added, removed, a status); pages done tell only
/// their task's part (its gallery's key) and [progressPart].
class Downloads extends ChangeNotifier with Store {
  final Net net;
  final Settings settings;
  final Library library;
  final Map<String, Source> sources;
  final JsonFile? file;
  Downloads(this.net, this.settings, this.library, this.sources, [this.file]) {
    library.writes.onOpen = _pump;
    library.awayPart.addListener(() {
      notifyListeners();
      _pump();
    });
    settings.part(_onMobile).addListener(_networkMoved);
  }

  static const _onMobile = 'dl.autoMetered';

  final tasks = <DlTask>[];
  final _active = <String>{}; // keys with live workers

  /// Unfinished CBZ downloads collect pages here (cache dir), so the library only ever shows
  /// finished archives. Null keeps them beside the archive.
  String? workRoot;
  Directory _work(String key) => Directory(p.join(workRoot!, sha1.convert(utf8.encode(key)).toString()));
  bool paused = false;

  /// Whether the queue is [paused] because nothing more fits on the disk.
  bool get diskFull => paused && _diskFull;
  bool _diskFull = false;

  /// Sources a site of which asked for a long wait, until when: their tasks stay queued.
  final _askedToWait = <String, DateTime>{};
  Timer? _again;

  /// Until when [t], queued, waits because its site asked for it.
  DateTime? waitsUntil(DlTask t) => switch (_askedToWait[t.gallery.source]) {
        final u? when t.status == DlStatus.queued && u.isAfter(DateTime.now()) => u,
        _ => null,
      };

  /// Sources that give nothing more before the user passes a check (`browserCheck`) or signs in
  /// (`login`): their tasks stay queued.
  final _wants = <String, String>{};

  /// The task that tries whether a source in [_wants] gives something now; null until one starts.
  final _trying = <String, DlTask?>{};

  /// What [t], queued, waits for the user to do at its source: `browserCheck` or `login`.
  String? wants(DlTask t) => t.status == DlStatus.queued && !_trying.containsKey(t.gallery.source) ? _wants[t.gallery.source] : null;

  /// The sources with tasks that wait for the user, and what each [wants].
  Map<String, String> get wanting => {for (final t in tasks) t.gallery.source: ?wants(t)};

  /// Nothing more of [source] starts before the user does [what]: `browserCheck` or `login`.
  void needs(String source, String what) {
    _wants[source] = what;
    _trying.remove(source);
    notifyListeners();
  }

  /// Where nobody can sign in, `login` is a chapter the site keeps locked: only that one fails.
  String? _wantedBy(String source, Object e) => switch (e) {
        SourceException(code: 'browserCheck') => 'browserCheck',
        SourceException(code: 'login') when sources[source]?.canSignIn ?? false => 'login',
        _ => null,
      };

  /// The user did what [source] wants, or thinks so: one task tries, and the rest follow if it gets
  /// something.
  void tryAgain(String source) {
    if (!_wants.containsKey(source) || _trying.containsKey(source)) return;
    _trying[source] = null;
    _changed();
    _pump();
  }

  /// [t]'s source gave it something, or failed in another way.
  void _letIn(DlTask t) {
    final source = t.gallery.source;
    if (_trying[source] != t) return;
    _trying.remove(source);
    _wants.remove(source);
    _pump();
  }

  /// Whether [t] waits only for its turn.
  bool ready(DlTask t) =>
      t.status == DlStatus.queued &&
      (!_wants.containsKey(t.gallery.source) || _trying.containsKey(t.gallery.source) && _trying[t.gallery.source] == null) &&
      waitsUntil(t) == null &&
      !waitsForWifi(t);

  /// Goes on when the first of the waits is over; none while no task waits.
  void _wake() {
    _again?.cancel();
    _again = null;
    if (_askedToWait.isEmpty) return;
    DateTime? next;
    for (final t in tasks) {
      if (waitsUntil(t) case final u? when next == null || u.isBefore(next)) next = u;
    }
    if (next == null) return;
    _again = Timer(next.difference(DateTime.now()) + const Duration(seconds: 1), () {
      _changed();
      _pump();
    });
  }

  /// Whether the network is one paid by use, as the system tells. Only Android does.
  bool get metered => _metered;
  bool _metered = false;
  set metered(bool v) {
    if (v == _metered) return;
    _metered = v;
    _networkMoved();
  }

  bool get _autoWait => _metered && !settings.b(_onMobile);

  /// Whether [t], queued, waits because Hon added it by itself and there is no Wi-Fi.
  bool waitsForWifi(DlTask t) => t.auto && t.status == DlStatus.queued && _autoWait;

  void _networkMoved() {
    if (_autoWait) {
      for (final t in tasks.where((t) => t.auto && t.status == DlStatus.running)) {
        t._run?.stop(StopReason.paused);
      }
    }
    notifyListeners();
    _pump();
  }

  /// [t] waits for Wi-Fi no longer, as if the user had added it.
  void now(DlTask t) {
    onWanted(t.gallery.key);
    t.auto = false;
    _changed();
    _pump();
  }

  int pagesAtOnce = 3;

  /// Tries a page gets after its first.
  int retries = 3;

  /// Whether the user deleted what [key] is of, and is told when they ask for it again.
  bool Function(String key) deleted = (_) => false;
  void Function(String key) onWanted = (_) {};

  /// A page kept from reading it, if it came from that address.
  Future<Uint8List?> Function(Gallery g, int i, Uri from) readPage = (_, _, _) async => null;

  /// Waits between a page's tries.
  Duration Function(int attempt) retryWait = Retry.doubling;

  static List<(Gallery, Object?, bool)> _parse(Object? j) => j is List
      ? [for (final t in j) (Gallery.fromJson((t['gallery'] as Map).cast<String, dynamic>()), t['status'], t['auto'] == true)]
      : throw const FormatException('Not a list');

  Future<void> load() async {
    for (final (g, status, auto) in await file?.readAs(_parse) ?? const <(Gallery, Object?, bool)>[]) {
      tasks.add(DlTask(
          g,
          status == 'failed'
              ? DlStatus.failed
              : settings.b('dl.autoResume') && status != 'paused'
                  ? DlStatus.queued
                  : DlStatus.paused,
          auto));
    }
    await _sweep();
    _pump();
    notifyListeners();
  }

  /// Drops pages fetched for downloads no longer listed.
  Future<void> _sweep() async {
    final root = workRoot;
    if (root == null || !await Directory(root).exists()) return;
    final keep = {for (final t in tasks) _work(t.gallery.key).path};
    await for (final e in Directory(root).list()) {
      if (e is Directory && !keep.contains(e.path)) await _drop(e);
    }
  }

  Future<void> _drop(Directory d) async {
    try {
      await d.delete(recursive: true);
    } on FileSystemException {
      // Already gone, or busy; the next start sweeps it.
    }
  }

  /// A removed task's pages go once nothing works on it and it wasn't added back.
  void _forget(String key) {
    if (workRoot == null || _active.contains(key) || tasks.any((t) => t.gallery.key == key)) return;
    unawaited(_drop(_work(key)));
  }

  void _save() => file?.schedule(() => [
        for (final t in tasks)
          if (t.status != DlStatus.done) {'gallery': t.gallery.toJson(), 'status': t.status.name, if (t.auto) 'auto': true}
      ]);

  void _changed() {
    // With none left to wait, the next one asks its source as any other.
    bool left(String source) => tasks.any((t) => t.gallery.source == source && (t.status == DlStatus.queued || t.status == DlStatus.running));
    _wants.removeWhere((source, _) => !left(source));
    _trying.removeWhere((source, _) => !_wants.containsKey(source));
    _save();
    _wake();
    notifyListeners();
  }

  /// Pages done in any task.
  Part get progressPart => part(_progressPart);
  static const _progressPart = 'progress';

  // Pages finish several times a second across downloads; progress screens only need a few
  // updates a second.
  Timer? _progress;
  final _moved = <String>{};

  /// [t] got pages done; told to watchers a few times a second.
  @visibleForTesting
  void progressed(DlTask t) {
    _moved.add(t.gallery.key);
    _progress ??= Timer(const Duration(milliseconds: 150), () {
      _progress = null;
      final moved = [..._moved, _progressPart];
      _moved.clear();
      changed(moved, quiet: true);
    });
  }

  DlTask? taskFor(Gallery g) =>
      tasks.where((t) => t.gallery.key == g.key).firstOrNull;

  /// False if already saved or queued, unless it waited for Wi-Fi and the user asks for it now. A series queues each chapter not saved yet, so adding it
  /// again picks up new chapters. [auto]: Hon does by itself, and what the user deleted stays so.
  bool add(Gallery g, {bool auto = false}) => _add(g, auto: auto);

  /// [before]: the task whose place it takes, instead of the end.
  bool _add(Gallery g, {bool auto = false, DlTask? before}) {
    if (auto && deleted(g.key)) return false;
    if (!auto) onWanted(g.key);
    if (!g.isSeries && library.byKey.containsKey(g.key)) return false;
    final t = taskFor(g);
    if (t != null) {
      if (t.status != DlStatus.failed && t.status != DlStatus.done) {
        if (auto || !t.auto) return false;
        final waited = waitsForWifi(t);
        now(t);
        return waited;
      }
      tasks.remove(t);
    }
    final at = before == null ? -1 : tasks.indexOf(before);
    tasks.insert(at < 0 ? tasks.length : at, DlTask(g, DlStatus.queued, auto));
    _changed();
    _pump();
    return true;
  }

  /// Whether another download waits, so [t], waiting, can go before or after it.
  bool canMove(DlTask t) => t.status == DlStatus.queued && tasks.any((o) => o != t && o.status == DlStatus.queued);

  /// Puts the waiting ones of [which] ahead of all that wait, or after them, in the order they have.
  void move(Iterable<DlTask> which, {required bool first}) {
    final asked = which.toSet(), moved = [for (final t in tasks) if (t.status == DlStatus.queued && asked.contains(t)) t];
    if (moved.isEmpty) return;
    // Nothing that waits is above the first one, so what's moved doesn't change this place.
    final at = tasks.indexWhere((t) => t.status == DlStatus.queued);
    tasks.removeWhere(moved.contains);
    tasks.insertAll(first ? at : tasks.length, moved);
    _changed();
  }

  void pause(DlTask t) {
    if (t.status != DlStatus.queued && t.status != DlStatus.running) return;
    t.status = DlStatus.paused;
    t._run?.stop(StopReason.paused);
    _changed();
  }

  void resume(DlTask t) {
    if (t.status != DlStatus.paused && t.status != DlStatus.failed) return;
    t
      ..status = DlStatus.queued
      ..error = '';
    _changed();
    _pump();
  }

  void setPaused(bool v) => _setPaused(v);

  void _setPaused(bool v, {bool diskFull = false}) {
    paused = v;
    _diskFull = diskFull;
    if (v) _pauseRunning();
    _changed();
    _pump();
  }

  void retryFailed() {
    for (final t in tasks.where((t) => t.status == DlStatus.failed).toList()) {
      resume(t);
    }
  }

  void clearDone() {
    tasks.removeWhere((t) => t.status == DlStatus.done);
    _changed();
  }

  /// Whether nothing in the queue starts now: [paused], or the library's folder is away.
  bool get held => paused || library.away != null;

  /// How many quitting would cut short: running, or waiting while the queue goes on.
  int get going => tasks.where((t) => t.status == DlStatus.running || t.status == DlStatus.queued && !held).length;

  /// Drops everything unfinished (waiting, running, paused, failed). Returns how many.
  int cancelUnfinished() {
    final gone = tasks.where((t) => t.status != DlStatus.done).toList();
    for (final t in gone) {
      t.status = DlStatus.paused;
      t._run?.stop(StopReason.removed);
    }
    tasks.removeWhere(gone.contains);
    for (final t in gone) {
      _forget(t.gallery.key);
    }
    _changed();
    return gone.length;
  }

  void remove(DlTask t) {
    t.status = DlStatus.paused;
    t._run?.stop(StopReason.removed);
    tasks.remove(t);
    _forget(t.gallery.key);
    _changed();
  }

  Future<void> _write(DlTask t, Stop stop) async {
    await library.deletions.settle(t.gallery);
    await library.writes.title((w) => _run(t, stop, w), giveWay: () => stop.stop(StopReason.paused));
  }

  /// Whether the system told Hon to stop working: what runs goes back to waiting with its
  /// pages kept, and nothing starts until it's over.
  bool get stopped => _stopped;
  bool _stopped = false;
  set stopped(bool v) {
    if (v == _stopped) return;
    _stopped = v;
    if (v) {
      _pauseRunning();
    } else {
      _pump();
    }
  }

  void _pauseRunning() {
    for (final t in tasks.where((t) => t.status == DlStatus.running)) {
      t._run?.stop(StopReason.paused);
    }
  }

  void _pump() {
    while (!held && !_stopped && library.writes.open && _active.length < settings.i('dl.galleries')) {
      // A paused task may still be finishing a page; never start it twice.
      final t = tasks
          .where((t) => ready(t) && !_active.contains(t.gallery.key))
          .firstOrNull;
      if (t == null) return;
      t.status = DlStatus.running;
      if (_trying.containsKey(t.gallery.source)) _trying[t.gallery.source] = t;
      final key = t.gallery.key;
      _active.add(key);
      final stop = t._run = Stop();
      // While the library's folder changes, it waits its turn again like a paused one.
      unawaited(_write(t, stop).catchError((Object e) => _failed(t, e)).whenComplete(() {
        _active.remove(key);
        // Stopped before its source gave anything: another tries.
        if (_trying[t.gallery.source] == t) _trying[t.gallery.source] = null;
        _forget(key);
        _changed();
        _pump();
      }));
    }
  }

  Future<void> _run(DlTask t, Stop stop, TitleWrite w) async {
    // The site can make any call wait (rate limits, retries) while the user pauses, removes or
    // cancels; then nothing may touch the disk, since they may have deleted the folder. Every
    // wait here goes through [step], which ends the task once it isn't wanted any more.
    final step = stop.step;
    try {
      final src = sources[t.gallery.source] ?? (throw SourceException(tr('Unknown source')));
      if (t.gallery.isSeries) return await _expand(src, t, stop);
      Gallery? series;
      if (t.gallery.chapter.isNotEmpty) {
        series = await step<Gallery>(_seriesFrom(src, t.gallery.series, stop));
        final listed = series.chapters.any((c) => c.id == t.gallery.chapter);
        // A chapter the site dropped can still finish with what we already had.
        if (listed || t.gallery.pages == 0) t.gallery = await step(src.chapter(series, t.gallery.chapter));
      } else {
        t.gallery = await step(src.detail(t.gallery, stop: stop));
      }
      final g = t.gallery;
      final Directory dir;
      if (series != null) {
        final home = await step(_homeOf(series));
        final at = series.chapters.indexWhere((c) => c.id == g.chapter).clamp(0, 1 << 20);
        String named({bool withId = false}) => p.join(home.path, expandChapter(settings.s('dl.chapter'), g, at, withId: withId));
        // Same number and title (another group's release): add the id too.
        final plain = Directory(named());
        dir = await step(_held(plain, g.key, w)) || !w.claim(plain.path) ? Directory(named(withId: true)) : plain;
      } else {
        dir = Directory(p.joinAll([library.root(), ...expandFolder(settings.s('dl.folder'), g)]));
      }
      // A template without {id} can map two galleries to one folder.
      final marker = File(p.join(dir.path, '.incomplete'));
      if (await step(_held(dir, g.key, w)) || !w.claim(dir.path)) throw _taken();
      final cbz = settings.s('dl.format') == 'cbz';
      // CBZs fill a folder in the cache; one an older version started in the library finishes there.
      final work = cbz && workRoot != null && !await step(_startedIn(dir, g.key)) ? _work(g.key) : dir;
      final info = File(p.join(work.path, 'info.json'));
      await step(w.prepare());
      await step(work.create(recursive: true));
      if (work == dir) await step(marker.writeAsString(g.key));

      final names = [for (var i = 0; i < g.pages; i++) expandFile(settings.s('dl.file'), g, i)], wanted = names.toSet(), have = <String>{};
      for (final f in await step(work.list().where((e) => e is File && isImage(e.path)).toList())) {
        final name = p.basenameWithoutExtension(f.path);
        // Pages saved under other names, before the template changed, would be in the archive twice.
        wanted.contains(name) || work == dir ? have.add(name) : await step(f.delete());
      }
      final todo = [
        for (final (i, name) in names.indexed)
          if (!have.contains(name)) i
      ];
      t.done = g.pages - todo.length;
      changed([g.key, _progressPart]);

      // The first page that fails ends the others: the chapter fails either way.
      final pages = stop.child(), pool = Pool(pagesAtOnce);
      Object? failure;
      await step(Future.wait([
        for (final i in todo)
          pool.run(() async {
            await _page(src, t, i, work, pages);
            t.done++;
            _letIn(t);
            progressed(t);
          }, stop: pages).catchError((Object e) {
            if (e is Stopped) return;
            failure ??= e;
            pages.stop();
          }),
      ]));
      if (failure != null) throw failure!;
      await step(info.writeAsString(g.encode()));
      if (series != null) {
        await step(w.prepare());
        await step(dir.parent.create(recursive: true));
        await step(File(p.join(dir.parent.path, 'info.json')).writeAsString(series.encode()));
        await step(_seriesArt(series, dir.parent.path, stop, w));
      }
      if (work == dir) await step(marker.delete());
      if (cbz) await _toCbz(work, dir.path, stop, w);
      // Scan before marking it done: add() and the UI expect done tasks to be in the library.
      await library.scan(only: series != null ? [dir.parent.path] : [dir.path, '${dir.path}.cbz']);
      t.status = DlStatus.done;
      _letIn(t);
    } on Stopped {
      // Paused ones wait their turn again; removed ones are gone.
      if (t.status == DlStatus.running) t.status = DlStatus.queued;
    } catch (e) {
      await _failed(t, e);
    }
  }

  Future<void> _failed(DlTask t, Object e) async {
    final until = switch (e) {
      AskedToWait() => e.until,
      SourceException(code: 'limit') => sources[t.gallery.source]?.asksToWaitUntil,
      _ => null,
    };
    if (t.status != DlStatus.running) return;
    // It goes on once the library's folder is back.
    if (e is NotConnected || e is FolderClosed || e is FileSystemException && !await library.look()) {
      if (t.status == DlStatus.running) t.status = DlStatus.queued;
      return;
    }
    if (isDiskFull(e)) {
      // The next one wouldn't fit either. Pages already here stay for when there is room.
      t.status = DlStatus.queued;
      return _setPaused(true, diskFull: true);
    }
    if (_wantedBy(t.gallery.source, e) case final what?) {
      t.status = DlStatus.queued;
      return needs(t.gallery.source, what);
    }
    if (until != null) {
      _askedToWait[t.gallery.source] = until;
      t.status = DlStatus.queued;
    } else {
      t
        ..status = DlStatus.failed
        ..error = '$e';
      _letIn(t);
    }
  }

  static SourceException _taken() => SourceException(tr('Folder already holds another gallery. Add {id} to the folder template.'));

  Future<bool> _startedIn(Directory dir, String key) async {
    final marker = File(p.join(dir.path, '.incomplete'));
    return await marker.exists() && await marker.readAsString() == key;
  }

  /// Never fails the chapter.
  Future<void> _seriesArt(Gallery series, String folder, Stop stop, TitleWrite w) async {
    if (series.thumb.isEmpty || !settings.b('dl.seriesCover') || await stop.step(library.hasArt(folder))) return;
    try {
      final r = await stop.step(net.get(Uri.parse(series.thumb), source: series.source, later: true, stop: stop));
      if (r.status >= 400 || r.bytes.isEmpty) return;
      await stop.step(library.saveArt(folder, r.bytes, series.thumb, w: w));
    } on Stopped {
      rethrow;
    } on Exception {
      // Covers are optional; the chapter is what was asked for.
    }
  }

  /// [dir] holds a gallery other than [key], or one still downloading.
  Future<bool> _held(Directory dir, String key, TitleWrite w) async {
    if (library.writes.claimed(dir.path, w)) return true;
    final marker = File(p.join(dir.path, '.incomplete'));
    return await File(p.join(dir.path, 'info.json')).exists() ||
        await File('${dir.path}.cbz').exists() ||
        (await marker.exists() && await marker.readAsString() != key);
  }

  /// The folder [series]' chapters go in: the one its name and the template give now, or, when that
  /// isn't its own yet, the one it's in since its site named it otherwise or the template changed.
  Future<Directory> _homeOf(Gallery series) async {
    final named = Directory(p.joinAll([library.root(), ...expandFolder(settings.s('dl.folder'), series)]));
    final there = await _seriesIn(named);
    if (there == series.key) return named;
    final saved = library.byKey[series.key];
    if (saved != null && saved.isSeries && !saved.linked) {
      final home = Directory(library.placeOf(saved.path));
      // Still in an old library folder, it comes to this place too, unless another title has it.
      if ([null, series.key].contains(await _seriesIn(home))) return home;
    }
    if (there != null) throw _taken();
    return named;
  }

  /// The key of the series that has [folder]; empty when something else has it, null when nothing does.
  Future<String?> _seriesIn(Directory folder) async {
    final info = File(p.join(folder.path, 'info.json'));
    if (!await info.exists()) return null;
    final there = Gallery.decode(await info.readAsString());
    return there != null && there.isSeries ? there.key : '';
  }

  /// Throws when what a source says of a series can't be right: [_seriesFrom] goes by it.
  Future<void> Function(Source src, Gallery asked, Gallery answer) onSeries = (_, _, _) async {};

  Future<Gallery> _seriesFrom(Source src, Gallery series, Stop stop) async {
    final now = await src.detail(series, stop: stop);
    await onSeries(src, series, now);
    return now;
  }

  /// Only what the series' chapter filter shows.
  Future<List<Chapter>> Function(Gallery series) chaptersToGet = (s) async => s.chapters;

  /// Puts a queued series' chapters not saved or queued yet in its place.
  Future<void> _expand(Source src, DlTask t, Stop stop) async {
    final series = await stop.step(_seriesFrom(src, t.gallery, stop));
    if (series.chapters.isEmpty) throw SourceException(tr('{site} lists no chapters for this series', {'site': src.name}));
    for (final c in await stop.step(chaptersToGet(series))) {
      _add(series.chapterOf(c), auto: t.auto, before: t);
    }
    tasks.remove(t);
  }

  /// [retries] more tries after the first, each one request, and each asking the source for
  /// the page's address again (some move to a mirror). A page that arrives after its task was
  /// removed is dropped; a paused one keeps it so resuming doesn't fetch it again. One that
  /// arrives cut off is kept only when every try got the same: the site has no better one.
  Future<void> _page(Source src, DlTask t, int i, Directory dir, Stop stop) {
    final g = t.gallery;
    Uint8List? cut;
    return Retry(retries + 1, wait: retryWait, when: (e) => e is Exception && e is! AskedToWait && e is! NetworkRefused && _wantedBy(src.id, e) == null && !isDiskFull(e)).run((attempt) async {
      final original = settings.b('dl.original');
      final u = await src.pageUrl(g, i, attempt: attempt, original: original);
      // The original may have the name of the smaller one that was read.
      final had = attempt > 0 || original ? null : await readPage(g, i, u);
      final bytes = await wholePage(had ?? await _fetchPage(src, i, u, stop));
      final ext = imageExt(bytes, u.path);
      if (ext.isEmpty) throw NetException(tr('Page {page}: server sent no image', {'page': i + 1}));
      final part = cutOff(bytes);
      if (part) {
        final same = attempt > 0 && cut != null && listEquals(cut, bytes);
        cut = attempt == 0 || same ? bytes : null;
        if (!same || attempt < retries) throw NetException(tr('Page {page}: the image arrived cut off', {'page': i + 1}));
      }
      if (stop.reason == StopReason.removed) throw const Stopped(StopReason.removed);
      final name = expandFile(settings.s('dl.file'), g, i);
      final tmp = File(p.join(dir.path, '$name.part'));
      try {
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(p.join(dir.path, '$name.$ext'));
      } on FileSystemException {
        try {
          await tmp.delete();
        } on FileSystemException {
          // Never made, or its disk is gone.
        }
        rethrow;
      }
      if (part) t.cutPages.add(i + 1);
    }, stop: stop);
  }

  Future<Uint8List> _fetchPage(Source src, int i, Uri u, Stop stop) async {
    final r = await net.get(u, source: src.id, later: true, stop: stop, maxRetries: 0);
    if (r.noImage case final e?) {
      throw e is NetworkRefused ? e : NetException(tr('Page {page}: {error}', {'page': i + 1, 'error': e.message}), e.status);
    }
    return src.fixPage(u, r.bytes);
  }

  Future<void> _toCbz(Directory dir, String to, Stop stop, TitleWrite w) async {
    stop.check();
    final src = dir.path, part = await stop.step(w.archive('$to.cbz'));
    await stop.step(_packAway(src, part));
    await w.finish();
    await dir.delete(recursive: true);
  }

  /// Queues every favorite not saved or queued yet. Returns (seen, queued). The
  /// whole list is read first, so downloads don't compete with it for the site's limits and
  /// stopping while reading queues nothing; a page that comes in after [stop] isn't queued either.
  /// [onProgress] gets null `queued` while reading. [auto]: Hon does it by itself ([add]).
  Future<(int, int)> syncFavorites(Source s,
      {String query = '',
      String folder = '',
      void Function(int seen, int? queued)? onProgress,
      Stop? stop,
      bool auto = false,
      void Function(Gallery g)? onQueued}) async {
    var seen = 0, queued = 0;
    final found = <Gallery>[];
    bool queue(Gallery g) {
      if (settings.b('bl.downloads') && settings.verdict(g, 'downloads').action?.name == 'hide') return false;
      if (!add(g, auto: auto)) return false;
      onQueued?.call(g);
      return true;
    }

    String? cursor;
    var whole = false;
    do {
      final ResultPage r;
      try {
        r = await s.favorites(cursor: cursor, query: query, folder: folder, stop: stop);
      } on Stopped {
        break;
      }
      if (stop?.stopped ?? false) break;
      seen += r.items.length;
      found.addAll(r.items);
      onProgress?.call(seen, null);
      cursor = r.next;
      whole = cursor == null;
    } while (!whole && !(stop?.stopped ?? false));
    if (whole) {
      for (final g in found) {
        if (queue(g)) queued++;
      }
      onProgress?.call(seen, queued);
    }
    return (seen, queued);
  }
}
