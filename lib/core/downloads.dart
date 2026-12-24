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
import 'work.dart';
import 'change.dart';
import 'l10n.dart';

enum DlStatus { queued, running, paused, failed, done }

class DlTask {
  Gallery gallery;
  DlStatus status;
  int done = 0;
  String error = '';
  Stop? _run; // the last run's: a stale run can't touch the task once this one is stopped
  DlTask(this.gallery, [this.status = DlStatus.queued]);
}

/// One self-contained file: the details go inside as info.json.
void _pack(String src, String to) {
  final files = Directory(src).listSync().whereType<File>().where((f) => isImage(f.path) || p.basename(f.path) == 'info.json').toList()
    ..sort((a, b) => naturalCompare(a.path, b.path));
  final enc = ZipFileEncoder()..create(to);
  for (final f in files) {
    enc.addFileSync(f, p.basename(f.path), ZipFileEncoder.store);
  }
  enc.closeSync();
}

/// The whole store hears the queue change (added, removed, a status); pages done tell only
/// their task's part (its gallery's key) and [progressPart].
class Downloads extends ChangeNotifier with Store implements LibraryWriter {
  final Net net;
  final Settings settings;
  final Library library;
  final Map<String, Source> sources;
  final JsonFile? file;
  Downloads(this.net, this.settings, this.library, this.sources, [this.file]);

  final tasks = <DlTask>[];
  final _active = <String>{}; // keys with live workers
  final _targets = <String, String>{}; // library path being filled -> key

  /// Unfinished CBZ downloads collect pages here (cache dir), so the library only ever shows
  /// finished archives. Null keeps them beside the archive.
  String? workRoot;
  Directory _work(String key) => Directory(p.join(workRoot!, sha1.convert(utf8.encode(key)).toString()));
  bool paused = false;

  int _holds = 0;
  final _runs = <Future<void>>{};

  /// Nothing downloads until [release], whatever the user's own pause says. Done once nothing
  /// writes to the library any more; what was running waits its turn again.
  @override
  Future<void> hold() async {
    _holds++;
    for (final t in tasks.where((t) => t.status == DlStatus.running)) {
      t._run?.stop(StopReason.paused);
    }
    await Future.wait([..._runs]);
  }

  @override
  void release() {
    _holds--;
    _pump();
  }

  /// Waits between a page's tries.
  Duration Function(int attempt) retryWait = Retry.doubling;

  static List<(Gallery, Object?)> _parse(Object? j) => j is List
      ? [for (final t in j) (Gallery.fromJson((t['gallery'] as Map).cast<String, dynamic>()), t['status'])]
      : throw const FormatException('Not a list');

  Future<void> load() async {
    for (final (g, status) in await file?.readAs(_parse) ?? const <(Gallery, Object?)>[]) {
      tasks.add(DlTask(
          g,
          status == 'failed'
              ? DlStatus.failed
              : settings.b('dl.autoResume') && status != 'paused'
                  ? DlStatus.queued
                  : DlStatus.paused));
    }
    await _sweep();
    _pump();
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
          if (t.status != DlStatus.done) {'gallery': t.gallery.toJson(), 'status': t.status.name}
      ]);

  void _changed() {
    _save();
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

  /// False if already saved or queued. A series queues each chapter not saved yet, so adding it
  /// again picks up new chapters.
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

  void setPaused(bool v) {
    paused = v;
    if (v) {
      for (final t in tasks.where((t) => t.status == DlStatus.running)) {
        t._run?.stop(StopReason.paused);
      }
    }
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

  void _pump() {
    while (!paused && _holds == 0 && _active.length < settings.i('dl.galleries')) {
      // A paused task may still be finishing a page; never start it twice.
      final t = tasks
          .where((t) => t.status == DlStatus.queued && !_active.contains(t.gallery.key))
          .firstOrNull;
      if (t == null) return;
      t.status = DlStatus.running;
      final key = t.gallery.key;
      _active.add(key);
      final stop = t._run = Stop();
      late final Future<void> run;
      run = _run(t, stop).whenComplete(() {
        _runs.remove(run);
        _active.remove(key);
        _forget(key);
        _changed();
        _pump();
      });
      _runs.add(run);
    }
  }

  Future<void> _run(DlTask t, Stop stop) async {
    // The site can make any call wait (rate limits, retries) while the user pauses, removes or
    // cancels; then nothing may touch the disk, since they may have deleted the folder. Every
    // wait here goes through [step], which ends the task once it isn't wanted any more.
    final step = stop.step;
    String? claimed;
    try {
      final src = sources[t.gallery.source] ?? (throw SourceException(tr('Unknown source')));
      if (t.gallery.isSeries) return await _expand(src, t, stop);
      Gallery? series;
      if (t.gallery.chapter.isNotEmpty) {
        series = await step<Gallery>(src.detail(t.gallery.series, stop: stop));
        final listed = series.chapters.any((c) => c.id == t.gallery.chapter);
        // A chapter the site dropped can still finish with what we already had.
        if (listed || t.gallery.pages == 0) t.gallery = await step(src.chapter(series, t.gallery.chapter));
      } else {
        t.gallery = await step(src.detail(t.gallery, stop: stop));
      }
      final g = t.gallery;
      final Directory dir;
      if (series != null) {
        final home = Directory(p.joinAll([library.root(), ...expandFolder(settings.s('dl.folder'), series)]));
        await step(_claimSeries(home, series));
        final seg = expandChapter(settings.s('dl.chapter'), g, series.chapters.indexWhere((c) => c.id == g.chapter).clamp(0, 1 << 20));
        // Same number and title (another group's release): add the id too.
        final plain = Directory(p.join(home.path, seg));
        dir = await step(_held(plain, g.key)) ? Directory(p.join(home.path, safeSegment('$seg [${g.chapter}]'))) : plain;
      } else {
        dir = Directory(p.joinAll([library.root(), ...expandFolder(settings.s('dl.folder'), g)]));
      }
      // A template without {id} can map two galleries to one folder.
      final marker = File(p.join(dir.path, '.incomplete'));
      if (await step(_held(dir, g.key))) throw _taken();
      if (_targets[dir.path] case final other? when other != g.key) throw _taken();
      _targets[dir.path] = g.key;
      claimed = dir.path;
      final cbz = settings.s('dl.format') == 'cbz';
      // CBZs fill a folder in the cache; one an older version started in the library finishes there.
      final work = cbz && workRoot != null && settings.b('dl.inCache') && !await step(_startedIn(dir, g.key)) ? _work(g.key) : dir;
      final info = File(p.join(work.path, 'info.json'));
      if (beforeWrite case final before?) await step(before());
      await step(work.create(recursive: true));
      if (work == dir) await step(marker.writeAsString(g.key));

      final have = await step(work.list().where((e) => e is File && isImage(e.path)).map((e) => p.basenameWithoutExtension(e.path)).toSet());
      final todo = [
        for (var i = 0; i < g.pages; i++)
          if (!have.contains(expandFile(settings.s('dl.file'), g, i))) i
      ];
      t.done = g.pages - todo.length;
      changed([g.key, _progressPart]);

      // The first page that fails ends the others: the chapter fails either way.
      final pages = stop.child(), pool = Pool(settings.i('dl.pages'));
      Object? failure;
      await step(Future.wait([
        for (final i in todo)
          pool.run(() async {
            await _page(src, g, i, work, pages);
            t.done++;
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
        await step(dir.parent.create(recursive: true));
        await step(File(p.join(dir.parent.path, 'info.json')).writeAsString(series.encode()));
        await step(_seriesArt(series, dir.parent.path, stop));
      }
      if (work == dir) await step(marker.delete());
      if (cbz) await _toCbz(work, dir.path, stop);
      // Scan before marking it done: add() and the UI expect done tasks to be in the library.
      await library.scan(only: series != null ? [dir.parent.path] : [dir.path, '${dir.path}.cbz']);
      t.status = DlStatus.done;
    } on Stopped {
      // Paused ones wait their turn again; removed ones are gone.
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

  static SourceException _taken() => SourceException(tr('Folder already holds another gallery. Add {id} to the folder template.'));

  Future<bool> _startedIn(Directory dir, String key) async {
    final marker = File(p.join(dir.path, '.incomplete'));
    return await marker.exists() && await marker.readAsString() == key;
  }

  /// Never fails the chapter.
  Future<void> _seriesArt(Gallery series, String folder, Stop stop) async {
    if (series.thumb.isEmpty || !settings.b('dl.seriesCover') || await stop.step(library.hasArt(folder))) return;
    try {
      final r = await stop.step(net.get(Uri.parse(series.thumb), source: series.source, later: true, stop: stop));
      if (r.status >= 400 || r.bytes.isEmpty) return;
      await stop.step(library.saveArt(folder, r.bytes, series.thumb));
    } on Stopped {
      rethrow;
    } on Exception {
      // Covers are optional; the chapter is what was asked for.
    }
  }

  /// [dir] holds a gallery other than [key], or one still downloading.
  Future<bool> _held(Directory dir, String key) async {
    if (_targets[dir.path] case final other? when other != key) return true;
    final marker = File(p.join(dir.path, '.incomplete'));
    return await File(p.join(dir.path, 'info.json')).exists() ||
        await File('${dir.path}.cbz').exists() ||
        (await marker.exists() && await marker.readAsString() != key);
  }

  /// A series folder may only hold that series.
  Future<void> _claimSeries(Directory home, Gallery series) async {
    final info = File(p.join(home.path, 'info.json'));
    if (!await info.exists()) return;
    final there = Gallery.decode(await info.readAsString());
    if (there == null || !there.isSeries || there.key != series.key) throw _taken();
  }

  /// Only what the series' chapter filter shows.
  Future<List<Chapter>> Function(Gallery series) chaptersToGet = (s) async => s.chapters;

  /// Runs before the first write to the library (Android's `.nomedia`).
  Future<void> Function()? beforeWrite;

  /// Replaces a queued series with its chapters not saved or queued yet.
  Future<void> _expand(Source src, DlTask t, Stop stop) async {
    final series = await stop.step(src.detail(t.gallery, stop: stop));
    if (series.chapters.isEmpty) throw SourceException(tr('{site} lists no chapters for this series', {'site': src.name}));
    tasks.remove(t);
    for (final c in await stop.step(chaptersToGet(series))) {
      add(series.chapterOf(c));
    }
  }

  /// `dl.retries` more tries after the first, each one request, and each asking the source for
  /// the page's address again (some move to a mirror). A page that arrives after its task was
  /// removed is dropped; a paused one keeps it so resuming doesn't fetch it again.
  Future<void> _page(Source src, Gallery g, int i, Directory dir, Stop stop) =>
      Retry(settings.i('dl.retries') + 1, wait: retryWait).run((attempt) async {
        final u = await src.pageUrl(g, i, attempt: attempt, original: settings.b('dl.original'));
        final r = await net.get(u, source: src.id, later: true, stop: stop, maxRetries: 0);
        if (r.status >= 400 || r.bytes.isEmpty) {
          throw NetException(r.status >= 400 ? tr('Page {page}: server sent error {status}', {'page': i + 1, 'status': r.status}) : tr('Page {page}: server sent nothing', {'page': i + 1}));
        }
        final bytes = await src.fixPage(u, r.bytes);
        final ext = imageExt(bytes, u.path);
        if (ext.isEmpty) throw NetException(tr('Page {page}: server sent no image', {'page': i + 1}));
        if (stop.reason == StopReason.removed) throw const Stopped(StopReason.removed);
        final name = expandFile(settings.s('dl.file'), g, i);
        final tmp = File(p.join(dir.path, '$name.part'));
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(p.join(dir.path, '$name.$ext'));
      }, stop: stop);

  Future<void> _toCbz(Directory dir, String to, Stop stop) async {
    final cbz = '$to.cbz', part = '$cbz.part', src = dir.path;
    await stop.step(Directory(p.dirname(cbz)).create(recursive: true));
    try {
      await stop.step(Isolate.run(() => _pack(src, part)));
    } on Stopped {
      try {
        await File(part).delete();
      } on FileSystemException {
        // Never made, or already gone.
      }
      rethrow;
    }
    await File(part).rename(cbz);
    await dir.delete(recursive: true);
  }

  /// Queues every favorite not saved or queued yet. Returns (seen, queued). With `dl.listFirst`
  /// the whole list is read first, so downloads don't compete with it for the site's limits and
  /// stopping while reading queues nothing; a page that comes in after [stop] isn't queued either.
  /// [onProgress] gets null `queued` while reading.
  Future<(int, int)> syncFavorites(Source s,
      {String query = '',
      String folder = '',
      void Function(int seen, int? queued)? onProgress,
      Stop? stop,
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
      whole = cursor == null;
    } while (!whole && !(stop?.stopped ?? false));
    if (first && whole) {
      for (final g in found) {
        if (queue(g)) queued++;
      }
      onProgress?.call(seen, queued);
    }
    return (seen, queued);
  }
}
