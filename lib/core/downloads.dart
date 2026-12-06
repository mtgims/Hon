import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../sources/source.dart';
import 'library.dart';
import 'models.dart';
import 'naming.dart';
import 'net.dart';
import 'settings.dart';
import 'store.dart';
import 'generation.dart';

enum DlStatus { queued, running, paused, failed, done }

class DlTask {
  Gallery gallery;
  DlStatus status;
  int done = 0;
  String error = '';
  Object? run; // identity of the worker set allowed to touch this task
  DlTask(this.gallery, [this.status = DlStatus.queued]);
}

/// A task was paused, removed or cancelled while it waited.
class _Stopped implements Exception {}

class Downloads extends ChangeNotifier with Generation {
  final Net net;
  final Settings settings;
  final Library library;
  final Map<String, Source> sources;
  final JsonFile? file;
  Downloads(this.net, this.settings, this.library, this.sources, [this.file]);

  final tasks = <DlTask>[];
  final _active = <String>{}; // gallery keys with live workers
  final _targets = <String, String>{}; // library path being filled -> gallery key

  /// Where unfinished CBZ downloads collect their pages (in the cache dir), so the library
  /// folder only ever shows finished archives. Null keeps them beside their archive.
  String? workRoot;
  Directory _work(String key) => Directory(p.join(workRoot!, sha1.convert(utf8.encode(key)).toString()));
  bool paused = false;

  Future<void> load() async {
    final j = await file?.read();
    if (j is! List) return;
    for (final t in j) {
      final g = Gallery.fromJson((t['gallery'] as Map).cast<String, dynamic>());
      final failed = t['status'] == 'failed';
      tasks.add(DlTask(
          g,
          failed
              ? DlStatus.failed
              : settings.b('dl.autoResume') && t['status'] != 'paused'
                  ? DlStatus.queued
                  : DlStatus.paused));
    }
    await _sweep();
    _pump();
  }

  /// Drops the pages fetched for downloads that are no longer in the list.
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
      // Gone already; or busy, and the next start sweeps it.
    }
  }

  /// A removed task's fetched pages go once nothing works on it and it wasn't added again.
  void _forget(String key) {
    if (workRoot == null || _active.contains(key) || tasks.any((t) => t.gallery.key == key)) return;
    unawaited(_drop(_work(key)));
  }

  void _save() => file?.schedule(() => [
        for (final t in tasks)
          if (t.status != DlStatus.done) {'gallery': t.gallery.toJson(), 'status': t.status.name}
      ]);

  void _changed() {
    _save();
    notifyListeners();
  }

  // Pages finish several times a second across downloads; the screens showing progress
  // only need to hear about it a few times a second.
  Timer? _progress;
  void _progressed() => _progress ??= Timer(const Duration(milliseconds: 150), () {
        _progress = null;
        notifyListeners();
      });

  DlTask? taskFor(Gallery g) =>
      tasks.where((t) => t.gallery.key == g.key).firstOrNull;

  /// False when it is already downloaded or queued. A series queues each chapter that
  /// isn't saved yet, so adding it again picks up new chapters.
  bool add(Gallery g) {
    if (!g.isSeries && library.byKey.containsKey(g.key)) return false;
    final t = taskFor(g);
    if (t != null) {
      if (t.status != DlStatus.failed && t.status != DlStatus.done) return false;
      tasks.remove(t);
    }
    tasks.add(DlTask(g));
    _changed();
    _pump();
    return true;
  }

  void pause(DlTask t) {
    if (t.status != DlStatus.queued && t.status != DlStatus.running) return;
    t
      ..status = DlStatus.paused
      ..run = null;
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

  void setPaused(bool v) {
    paused = v;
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

  /// Drops everything not finished yet: waiting, running, paused and failed. Returns how many.
  int cancelUnfinished() {
    final gone = tasks.where((t) => t.status != DlStatus.done).toList();
    for (final t in gone) {
      t.run = null;
      t.status = DlStatus.paused; // stops workers at the next page
    }
    tasks.removeWhere(gone.contains);
    for (final t in gone) {
      _forget(t.gallery.key);
    }
    _changed();
    return gone.length;
  }

  void remove(DlTask t) {
    t.run = null;
    t.status = DlStatus.paused; // stops workers at the next page
    tasks.remove(t);
    _forget(t.gallery.key);
    _changed();
  }

  void _pump() {
    while (!paused && _active.length < settings.i('dl.galleries')) {
      // A paused task may still be finishing a page: never start it twice.
      final t = tasks
          .where((t) => t.status == DlStatus.queued && !_active.contains(t.gallery.key))
          .firstOrNull;
      if (t == null) return;
      t.status = DlStatus.running;
      final key = t.gallery.key;
      _active.add(key);
      final run = t.run = Object();
      _run(t, run).whenComplete(() {
        _active.remove(key);
        _forget(key);
        _changed();
        _pump();
      });
    }
  }

  bool _stopped(DlTask t, Object run) =>
      paused || t.run != run || t.status != DlStatus.running;

  Future<void> _run(DlTask t, Object run) async {
    // Asking the site can wait out a rate limit for a while. A task stopped meanwhile must not
    // go on to touch the disk: the user may have deleted the folder since.
    void check() {
      if (_stopped(t, run)) throw _Stopped();
    }

    String? claimed;
    try {
      final src = sources[t.gallery.source] ?? (throw SourceException('Unknown source'));
      if (t.gallery.isSeries) return await _expand(src, t);
      Gallery? series;
      if (t.gallery.chapter.isNotEmpty) {
        series = await src.detail(t.gallery.series);
        final listed = series.chapters.any((c) => c.id == t.gallery.chapter);
        // A chapter the site dropped can still finish with what it knew before.
        check();
        if (listed || t.gallery.pages == 0) t.gallery = await src.chapter(series, t.gallery.chapter);
      } else {
        t.gallery = await src.detail(t.gallery);
      }
      check();
      final g = t.gallery;
      final Directory dir;
      if (series != null) {
        final home = Directory(p.joinAll([library.root(), ...expandFolder(settings.s('dl.folder'), series)]));
        await _claimSeries(home, series);
        final seg = expandChapter(settings.s('dl.chapter'), g, series.chapters.indexWhere((c) => c.id == g.chapter).clamp(0, 1 << 20));
        // Two chapters with the same number and title (another group's release) get the id too.
        final plain = Directory(p.join(home.path, seg));
        dir = await _held(plain, g.key) ? Directory(p.join(home.path, safeSegment('$seg [${g.chapter}]'))) : plain;
      } else {
        dir = Directory(p.joinAll([library.root(), ...expandFolder(settings.s('dl.folder'), g)]));
      }
      // A template without {id} can map two galleries to one folder.
      final marker = File(p.join(dir.path, '.incomplete'));
      if (await _held(dir, g.key)) throw _taken();
      check();
      if (_targets[dir.path] case final other? when other != g.key) throw _taken();
      _targets[dir.path] = g.key;
      claimed = dir.path;
      final cbz = settings.s('dl.format') == 'cbz';
      // A CBZ fills a folder in the cache; one an older version started in the library
      // finishes there.
      final work = cbz && workRoot != null && settings.b('dl.inCache') && !await _startedIn(dir, g.key) ? _work(g.key) : dir;
      final info = File(p.join(work.path, 'info.json'));
      check();
      await beforeWrite?.call();
      check();
      await work.create(recursive: true);
      if (work == dir) await marker.writeAsString(g.key);

      final have = <String>{
        await for (final e in work.list()) if (e is File && isImage(e.path)) p.basenameWithoutExtension(e.path)
      };
      final todo = [
        for (var i = 0; i < g.pages; i++)
          if (!have.contains(expandFile(settings.s('dl.file'), g, i))) i
      ];
      t.done = g.pages - todo.length;
      notifyListeners();

      var next = 0;
      Object? failure;
      Future<void> worker() async {
        while (next < todo.length && failure == null && !_stopped(t, run)) {
          final i = todo[next++];
          try {
            await _page(src, g, i, work, stopped: () => _stopped(t, run), removed: () => !tasks.contains(t));
            t.done++;
            _progressed();
          } catch (e) {
            failure ??= e;
          }
        }
      }

      await Future.wait([for (var k = 0; k < settings.i('dl.pages'); k++) worker()]);
      if (failure != null) throw failure!;
      check();
      await info.writeAsString(g.encode());
      if (series != null) {
        await dir.parent.create(recursive: true);
        await File(p.join(dir.parent.path, 'info.json')).writeAsString(series.encode());
        await _seriesArt(series, dir.parent.path, check);
      }
      if (work == dir) await marker.delete();
      if (cbz) await _toCbz(work, dir.path);
      // Scan before marking it done: add() and the UI assume a done task is in
      // the library already.
      await library.scan();
      t.status = DlStatus.done;
    } on _Stopped {
      // Paused (with everything, or alone) waits its turn again; removed ones are gone.
      if (t.status == DlStatus.running) t.status = DlStatus.queued;
    } catch (e) {
      if (t.status == DlStatus.running) {
        t
          ..status = DlStatus.failed
          ..error = '$e';
      }
    } finally {
      if (claimed != null) _targets.remove(claimed);
    }
  }

  static SourceException _taken() => SourceException('Folder already holds another gallery. Add {id} to the folder template.');

  Future<bool> _startedIn(Directory dir, String key) async {
    final marker = File(p.join(dir.path, '.incomplete'));
    return await marker.exists() && await marker.readAsString() == key;
  }

  /// The site's cover for a series, kept in its folder. A missing one never fails the chapter.
  Future<void> _seriesArt(Gallery series, String folder, void Function() check) async {
    if (series.thumb.isEmpty || !settings.b('dl.seriesCover')) return;
    try {
      final r = await net.get(Uri.parse(series.thumb));
      if (r.status >= 400 || r.bytes.isEmpty) return;
      check();
      await library.saveArt(folder, r.bytes, series.thumb);
    } on _Stopped {
      rethrow;
    } on Exception {
      // Covers are a nicety; the chapter is what was asked for.
    }
  }

  /// Whether [dir] already holds a gallery other than [key], or one still downloading.
  Future<bool> _held(Directory dir, String key) async {
    if (_targets[dir.path] case final other? when other != key) return true;
    final marker = File(p.join(dir.path, '.incomplete'));
    return await File(p.join(dir.path, 'info.json')).exists() ||
        await File('${dir.path}.cbz').exists() ||
        (await marker.exists() && await marker.readAsString() != key);
  }

  /// A series folder may hold only that series.
  Future<void> _claimSeries(Directory home, Gallery series) async {
    final info = File(p.join(home.path, 'info.json'));
    Gallery? there;
    if (await info.exists()) {
      try {
        there = Gallery.fromJson(jsonDecode(await info.readAsString()) as Map<String, dynamic>);
      } on Exception {
        there = null;
      }
      if (there == null || !there.isSeries || there.key != series.key) {
        throw _taken();
      }
    }
  }

  /// Which of a series' chapters downloading it fetches: the ones its chapter filter shows.
  List<Chapter> Function(Gallery series) chaptersToGet = (s) => s.chapters;

  /// Runs before a download first writes to the library (Android's `.nomedia`).
  Future<void> Function()? beforeWrite;

  /// A series in the queue becomes its chapters that aren't saved or queued yet.
  Future<void> _expand(Source src, DlTask t) async {
    final series = await src.detail(t.gallery);
    if (series.chapters.isEmpty) throw SourceException('${src.name} lists no chapters for this series');
    tasks.remove(t);
    for (final c in chaptersToGet(series)) {
      add(series.chapterOf(c));
    }
  }

  /// Saves page [i]. Stops before each try once [stopped]; a page that arrives after its task
  /// was [removed] is dropped (a paused one keeps it, so resuming doesn't fetch it again).
  Future<void> _page(Source src, Gallery g, int i, Directory dir,
      {required bool Function() stopped, required bool Function() removed}) async {
    final tries = settings.i('dl.retries');
    for (var attempt = 0;; attempt++) {
      if (stopped()) throw _Stopped();
      try {
        final u = await src.pageUrl(g, i, attempt: attempt, original: settings.b('dl.original'));
        final r = await net.get(u);
        if (r.status >= 400 || r.bytes.isEmpty) {
          throw NetException('Page ${i + 1}: server sent ${r.status >= 400 ? 'error ${r.status}' : 'nothing'}');
        }
        final bytes = await src.fixPage(u, r.bytes);
        final ext = imageExt(bytes, u.path);
        if (ext.isEmpty) throw NetException('Page ${i + 1}: server sent no image');
        if (removed()) throw _Stopped();
        final name = expandFile(settings.s('dl.file'), g, i);
        final tmp = File(p.join(dir.path, '$name.part'));
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(p.join(dir.path, '$name.$ext'));
        return;
      } on _Stopped {
        rethrow;
      } on Exception {
        if (attempt >= tries) rethrow;
        await Future.delayed(Duration(seconds: 1 + attempt));
      }
    }
  }

  /// Packs the pages in [dir] into `[to].cbz`, then drops the folder.
  Future<void> _toCbz(Directory dir, String to) async {
    final cbz = '$to.cbz';
    final src = dir.path;
    await Directory(p.dirname(cbz)).create(recursive: true);
    // One self-contained file: the details travel inside as info.json.
    await Isolate.run(() {
      final files = Directory(src).listSync().whereType<File>().where((f) => isImage(f.path) || p.basename(f.path) == 'info.json').toList()
        ..sort((a, b) => naturalCompare(a.path, b.path));
      final enc = ZipFileEncoder()..create('$cbz.part');
      for (final f in files) {
        enc.addFileSync(f, p.basename(f.path), ZipFileEncoder.store);
      }
      enc.closeSync();
    });
    await File('$cbz.part').rename(cbz);
    await dir.delete(recursive: true);
  }

  /// Queues every favorite not yet saved. Returns (seen, queued).
  /// Queues every favorite not saved or queued yet. With `dl.listFirst` the whole list is read
  /// before anything is queued, so downloads don't compete with it for the site's request
  /// limits, and stopping while reading queues nothing. [onProgress] gets `queued` null while
  /// it is only reading.
  Future<(int, int)> syncFavorites(Source s,
      {String query = '',
      String folder = '',
      void Function(int seen, int? queued)? onProgress,
      bool Function()? cancelled,
      void Function(Gallery g)? onQueued}) async {
    final first = settings.b('dl.listFirst');
    var seen = 0, queued = 0;
    final found = <Gallery>[];
    bool queue(Gallery g) {
      if (settings.b('bl.downloads') && settings.verdict(g, 'downloads').action?.name == 'hide') return false;
      if (!add(g)) return false;
      onQueued?.call(g);
      return true;
    }

    String? cursor;
    do {
      final r = await s.favorites(cursor: cursor, query: query, folder: folder);
      seen += r.items.length;
      if (first) {
        found.addAll(r.items);
        onProgress?.call(seen, null);
      } else {
        for (final g in r.items) {
          if (queue(g)) queued++;
        }
        onProgress?.call(seen, queued);
      }
      cursor = r.next;
    } while (cursor != null && !(cancelled?.call() ?? false));
    if (first && cursor == null) {
      for (final g in found) {
        if (queue(g)) queued++;
      }
      onProgress?.call(seen, queued);
    }
    return (seen, queued);
  }
}
