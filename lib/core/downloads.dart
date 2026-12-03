import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../sources/source.dart';
import 'library.dart';
import 'models.dart';
import 'naming.dart';
import 'net.dart';
import 'settings.dart';
import 'store.dart';

enum DlStatus { queued, running, paused, failed, done }

class DlTask {
  Gallery gallery;
  DlStatus status;
  int done = 0;
  String error = '';
  Object? run; // identity of the worker set allowed to touch this task
  DlTask(this.gallery, [this.status = DlStatus.queued]);
}

class Downloads extends ChangeNotifier {
  final Net net;
  final Settings settings;
  final Library library;
  final Map<String, Source> sources;
  final JsonFile? file;
  Downloads(this.net, this.settings, this.library, this.sources, [this.file]);

  final tasks = <DlTask>[];
  final _active = <String>{}; // gallery keys with live workers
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
    _pump();
  }

  void _save() => file?.schedule(() => [
        for (final t in tasks)
          if (t.status != DlStatus.done) {'gallery': t.gallery.toJson(), 'status': t.status.name}
      ]);

  void _changed() {
    _save();
    notifyListeners();
  }

  DlTask? taskFor(Gallery g) =>
      tasks.where((t) => t.gallery.key == g.key).firstOrNull;

  /// False when it is already downloaded or queued.
  bool add(Gallery g) {
    if (library.byKey.containsKey(g.key)) return false;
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

  void remove(DlTask t) {
    t.run = null;
    t.status = DlStatus.paused; // stops workers at the next page
    tasks.remove(t);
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
        _changed();
        _pump();
      });
    }
  }

  bool _stopped(DlTask t, Object run) =>
      paused || t.run != run || t.status != DlStatus.running;

  Future<void> _run(DlTask t, Object run) async {
    try {
      final src = sources[t.gallery.source] ?? (throw SourceException('Unknown source'));
      t.gallery = await src.detail(t.gallery);
      final g = t.gallery;
      final dir = Directory(p.joinAll([library.root(), ...expandFolder(settings.s('dl.folder'), g)]));
      // A template without {id} can map two galleries to one folder.
      final marker = File(p.join(dir.path, '.incomplete'));
      final info = File(p.join(dir.path, 'info.json'));
      if (await info.exists() ||
          await File('${dir.path}.cbz').exists() ||
          (await marker.exists() && await marker.readAsString() != g.key)) {
        throw SourceException('Folder already holds another gallery. Add {id} to the folder template.');
      }
      await dir.create(recursive: true);
      await marker.writeAsString(g.key);

      final have = <String>{
        await for (final e in dir.list()) if (e is File && isImage(e.path)) p.basenameWithoutExtension(e.path)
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
            await _page(src, g, i, dir);
            t.done++;
            notifyListeners();
          } catch (e) {
            failure ??= e;
          }
        }
      }

      await Future.wait([for (var k = 0; k < settings.i('dl.pages'); k++) worker()]);
      if (failure != null) throw failure!;
      if (_stopped(t, run)) {
        if (t.status == DlStatus.running) t.status = DlStatus.queued;
        return;
      }
      await info.writeAsString(g.encode());
      await marker.delete();
      if (settings.s('dl.format') == 'cbz') await _toCbz(dir, g);
      // Scan before marking it done: add() and the UI assume a done task is in
      // the library already.
      await library.scan();
      t.status = DlStatus.done;
    } catch (e) {
      if (t.status == DlStatus.running) {
        t
          ..status = DlStatus.failed
          ..error = '$e';
      }
    }
  }

  Future<void> _page(Source src, Gallery g, int i, Directory dir) async {
    final tries = settings.i('dl.retries');
    for (var attempt = 0;; attempt++) {
      try {
        final u = await src.pageUrl(g, i, attempt: attempt, original: settings.b('dl.original'));
        final r = await net.get(u);
        final ext = imageExt(r.bytes, u.path);
        if (r.status >= 400 || ext.isEmpty) {
          throw NetException('Page ${i + 1}: server sent ${r.status >= 400 ? 'error ${r.status}' : 'no image'}');
        }
        final name = expandFile(settings.s('dl.file'), g, i);
        final tmp = File(p.join(dir.path, '$name.part'));
        await tmp.writeAsBytes(r.bytes, flush: true);
        await tmp.rename(p.join(dir.path, '$name.$ext'));
        return;
      } on Exception {
        if (attempt >= tries) rethrow;
        await Future.delayed(Duration(seconds: 1 + attempt));
      }
    }
  }

  Future<void> _toCbz(Directory dir, Gallery g) async {
    final cbz = '${dir.path}.cbz';
    final src = dir.path;
    final firstImage = await Isolate.run(() {
      final files = Directory(src).listSync().whereType<File>().where((f) => isImage(f.path) || p.basename(f.path) == 'info.json').toList()
        ..sort((a, b) => naturalCompare(a.path, b.path));
      final enc = ZipFileEncoder()..create('$cbz.part');
      for (final f in files) {
        enc.addFileSync(f, p.basename(f.path), ZipFileEncoder.store);
      }
      enc.closeSync();
      return files.where((f) => isImage(f.path)).first.path;
    });
    await File('$cbz.part').rename(cbz);
    await File('$cbz.json').writeAsString(g.encode());
    await File(firstImage).copy('$cbz.cover');
    await dir.delete(recursive: true);
  }

  /// Queues every favorite not yet saved. Returns (seen, queued).
  Future<(int, int)> syncFavorites(Source s,
      {String query = '', String folder = '', void Function(int seen, int queued)? onProgress, bool Function()? cancelled}) async {
    var seen = 0, queued = 0;
    String? cursor;
    do {
      final r = await s.favorites(cursor: cursor, query: query, folder: folder);
      for (final g in r.items) {
        seen++;
        if (settings.b('bl.downloads') && settings.verdict(g, 'downloads').action?.name == 'hide') continue;
        if (add(g)) queued++;
      }
      onProgress?.call(seen, queued);
      cursor = r.next;
    } while (cursor != null && !(cancelled?.call() ?? false));
    return (seen, queued);
  }
}
