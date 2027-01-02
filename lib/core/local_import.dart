import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'archive_copy.dart';
import 'import_plan.dart';
import 'l10n.dart';
import 'library.dart';
import 'local_pages.dart';
import 'library_writes.dart';
import 'local_works.dart';
import 'models.dart';
import 'naming.dart';
import 'reading_mode.dart';
import 'settings.dart';
import 'shelf.dart';
import 'work.dart';

export 'import_plan.dart';

/// A running or finished import.
class ImportRun {
  final int total, bytes;
  ImportRun(this.total, this.bytes);

  /// The title being copied, and how many are done with (failed ones too).
  String title = '';
  int done = 0, copied = 0, imported = 0;
  final failed = <({String name, String why})>[];
  final stop = Stop();
  bool over = false;

  double? get progress => bytes == 0 ? null : (copied / bytes).clamp(0, 1);
}

typedef _Made = ({String path, String key, PlannedWork work});

/// Brings the user's own files into the library folder: copied, laid out as Hon's downloads are,
/// with their details in an info.json inside. A title shows up once it's whole.
class LocalImport extends ChangeNotifier {
  LocalImport(this._library, this._shelf, this._settings, String inbox) : inbox = Directory(inbox);
  final Library _library;
  final Shelf _shelf;
  final Settings _settings;

  /// Where the phones' pickers put their copies of what Hon can't read in place. They're moved into
  /// the library, or dropped; the user's own files are never changed.
  final Directory inbox;

  /// Whether there's a [run] to show: apart from its progress, which the library needn't hear.
  final active = ValueNotifier(false);

  ImportRun? get run => _run;
  ImportRun? _run;
  bool get running => _run != null && !_run!.over;

  /// [onFiles] hears how many files were read so far.
  Future<ImportPlan> look(Picked picked, {Stop? stop, void Function(int files)? onFiles}) async {
    final root = _library.root();
    final found = await findWorks([for (final x in picked.paths) p.normalize(x)], nameless: p.normalize(inbox.path), library: root, stop: stop, onFiles: onFiles);
    await (stop ?? Stop()).step(_library.known());
    return ImportPlan(_library, _shelf, picked, found, root: root);
  }

  /// Drops the picker's copies.
  Future<void> emptyInbox() async {
    try {
      await inbox.delete(recursive: true);
    } on FileSystemException {
      // Never made, or tried again on the next start.
    }
  }

  void dismiss() {
    if (running) return;
    _run = null;
    active.value = false;
    notifyListeners();
  }

  int _told = 0;
  void _moved(int bytes) {
    final r = _run!;
    r.copied += bytes;
    final now = r.bytes == 0 ? 0 : r.copied * 200 ~/ r.bytes;
    if (now == _told) return;
    _told = now;
    notifyListeners();
  }

  /// Imports what's ticked in [plan], one title after another. Stopping keeps the titles that are
  /// whole and leaves nothing of the one it was at.
  Future<ImportRun> start(ImportPlan plan) async {
    if (running) return _run!;
    final works = plan.chosen.toList();
    final run = _run = ImportRun(works.length, works.fold(0, (n, w) => n + w.bytes));
    _told = 0;
    active.value = true;
    notifyListeners();
    final made = <_Made>[];
    final since = Stopwatch()..start();
    Future<void> show() async {
      if (made.isEmpty) return;
      final now = [...made];
      made.clear();
      await _library.scan(only: {for (final m in now) m.path});
      await _shelve(now, plan.categories);
      run.imported += now.length;
      since.reset();
    }

    try {
      for (final w in works) {
        run.stop.check();
        run.title = w.title;
        notifyListeners();
        final before = run.copied;
        try {
          if (w.into case final into?) await _library.deletions.settleSeries(into);
          made.add(await _library.writes.title((t) => _bring(w, plan, t, run.stop), series: w.into, stop: run.stop));
        } on Stopped {
          rethrow;
        } on Exception catch (e) {
          run.failed.add((name: w.title, why: _why(e)));
          // Every other title would fail the same way.
          if (_full(e) || _library.away != null) break;
        }
        run.done++;
        _moved(before + w.bytes - run.copied);
        if (since.elapsed > const Duration(seconds: 2)) await show();
      }
    } on Stopped {
      // What was finished is kept.
    } finally {
      await show();
      await emptyInbox();
      run.over = true;
      if (run.failed.isEmpty) {
        _run = null;
        active.value = false;
      }
      notifyListeners();
    }
    return run;
  }

  // By key: the library's folder may have changed since they were made.
  Future<void> _shelve(List<_Made> made, List<String> categories) async {
    final add = <Gallery>[];
    for (final (path: _, :key, :work) in made) {
      final it = _library.byKey[key];
      if (it == null) continue;
      add.add(it.gallery);
      final series = it.gallery.seriesKey;
      if (work.into == null && (work.work.comic?.rightToLeft ?? false) && _settings.seriesChoice(SeriesChoice.mode, series) == null) _settings.setSeriesChoices(SeriesChoice.mode, {series: 'rtl'});
      if (work.into != null && _shelf.contains(it.gallery)) await _shelf.refresh(it.gallery, news: false, sure: true);
    }
    if (add.isNotEmpty) _shelf.addAll(add, categories: categories);
  }

  static bool _full(Exception e) => e is FileSystemException && const {28, 112, 122}.contains(e.osError?.errorCode);

  static String _why(Exception e) => switch (e) {
        _ when _full(e) => tr('The disk is full'),
        FormatException(:final message) => message,
        FileSystemException(:final message, :final osError, :final path) => [osError?.message ?? message, ?path].join(': '),
        _ => '$e',
      };

  static String _newId() {
    final r = Random.secure();
    return [for (var i = 0; i < 6; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
  }

  /// The details of a title that has none of its own.
  static Gallery described(LocalWork w, String title, {required String id}) {
    final c = w.comic;
    return Gallery(
      source: 'local',
      id: id,
      title: title.trim(),
      url: w.series ? '' : c?.web ?? '',
      description: c?.summary ?? '',
      posted: c?.date,
      tags: [...?c?.tags],
      kind: w.series ? 'series' : 'gallery',
      pages: w.series ? 0 : w.parts.single.pages,
      chapters: [...w.chapters],
    );
  }

  Future<_Made> _bring(PlannedWork w, ImportPlan plan, TitleWrite t, Stop stop) async {
    // Deleted since, it's copied after all.
    if (_library.byKey[w.left] case final it?) return (path: it.path, key: it.gallery.key, work: w);
    final (path, key) = w.inPlace
        ? await _adopt(w, plan, t, stop)
        : w.work.series
            ? await _series(w, t, stop)
            : await _single(w, t, stop);
    return (path: path, key: key, work: w);
  }

  /// A free path for [g] under the library folder, from the user's folder template.
  Future<String> _place(Gallery g, TitleWrite t) => _free(p.joinAll([_library.root(), ...expandFolder(_settings.s('dl.folder'), g)]), t);

  static Future<String> _free(String path, TitleWrite t) async {
    for (var i = 1;; i++) {
      final free = i == 1 ? path : '$path ($i)';
      if (!await FileSystemEntity.isDirectory(free) && !await File(free).exists() && !await File('$free.cbz').exists() && t.claim(free)) return free;
    }
  }

  /// [part] on its way to [to], shown once [t] finishes. [g]: its details.
  Future<String> _copy(LocalPart part, String to, Gallery g, TitleWrite t, Stop stop) async {
    if (part.folder) {
      await t.folder(to);
      await _copyFolder(part, to, g, stop);
      return to;
    }
    await _copyArchive(part.path, await t.archive('$to.cbz'), part.hon == null ? g : null, stop);
    return '$to.cbz';
  }

  Future<(String, String)> _single(PlannedWork w, TitleWrite t, Stop stop) async {
    final part = w.work.parts.single, g = part.hon ?? described(w.work, w.title, id: _newId());
    final at = await _copy(part, await _place(g, t), g, t, stop);
    await t.finish();
    return (at, g.key);
  }

  Future<(String, String)> _series(PlannedWork w, TitleWrite t, Stop stop) async {
    final into = w.into == null ? null : _library.byKey[w.into], own = w.work.hon;
    final adding = w.missingFrom(into);
    final Gallery series;
    if (into != null) {
      series = own != null ? into.gallery : _joined(into.gallery, [for (final (_, c) in adding) c]);
    } else {
      series = own ?? described(w.work, w.title, id: _newId());
      if (series.chapters.isEmpty) series.chapters = [...w.work.chapters];
    }
    final home = into?.path ?? await _place(series, t);
    if (into == null) {
      await t.folder(home);
      if (w.work.art case final art?) await File(art).copy(p.join(home, 'cover${p.extension(art).toLowerCase()}'));
    }
    final numbers = {for (final c in series.chapters) c.id: c};
    for (final (part, c) in adding) {
      stop.check();
      await _copy(part, await _free(p.join(home, part.name), t), part.hon ?? series.chapterOf(numbers[c.id] ?? c), t, stop);
    }
    if (into == null) await _writeInfo(home, series);
    await t.finish();
    if (into != null) {
      if (own == null) await _writeInfo(home, series);
      // The next write to this series builds on it.
      await _library.scan(only: {home});
    }
    return (home, series.key);
  }

  /// [series] with [more] chapters. A number it already has would make the new chapter pass for
  /// another copy of the old one, so that one goes without.
  static Gallery _joined(Gallery series, List<Chapter> more) {
    final numbers = {for (final c in series.chapters) ?c.number};
    final all = [
      ...series.chapters,
      for (final c in more)
        c.number == null || numbers.add(c.number!)
            ? c
            : Chapter(id: c.id, title: c.title.isEmpty ? c.id : c.title, posted: c.posted, pages: c.pages, language: c.language, groups: c.groups),
    ];
    if (all.every((c) => c.number != null)) all.sort((a, b) => a.number!.compareTo(b.number!));
    return Gallery.fromJson({...series.toJson(), 'chapters': [for (final c in all) c.toJson()]});
  }

  static Future<void> _writeInfo(String folder, Gallery g) async {
    final tmp = File(p.join(folder, 'info.json.part'));
    await tmp.writeAsString(g.encode(), flush: true);
    await tmp.rename(p.join(folder, 'info.json'));
  }

  bool _isCopy(String path) => p.isWithin(inbox.path, path);

  /// The picker's copy [from] as [to], without a second one where both are on the same storage.
  static Future<void> _take(String from, String to) async {
    try {
      await File(from).rename(to);
    } on FileSystemException {
      await File(from).copy(to);
      await File(from).delete();
    }
  }

  Future<void> _copyFolder(LocalPart part, String to, Gallery g, Stop stop) async {
    final files = part.images.isNotEmpty ? part.images : [
      await for (final e in Directory(part.path).list(followLinks: false))
        if (e is File && isImage(e.path) && !p.basename(e.path).startsWith('.')) e.path,
    ];
    final names = <String>{};
    for (final (i, path) in files.indexed) {
      stop.check();
      var name = p.basename(path);
      // Picked from different folders.
      if (!names.add(name.toLowerCase())) names.add((name = '${i + 1} $name').toLowerCase());
      final copy = File(p.join(to, name));
      _isCopy(path) ? await _take(path, copy.path) : await File(path).copy(copy.path);
      _moved(await copy.length());
    }
    await _writeInfo(to, g);
  }

  /// [g]: the details to put inside, or null to keep the archive's own.
  Future<void> _copyArchive(String from, String to, Gallery? g, Stop stop) async {
    final info = g?.encode();
    if (!_isCopy(from)) return copyArchive(from, to, info: info, stop: stop, onBytes: _moved);
    if (info == null || await describeArchive(from, info)) return _take(from, to);
    await copyArchive(from, to, info: info, stop: stop, onBytes: _moved);
    await File(from).delete();
  }

  /// A title already in the library folder: its details go in where it is, under the id it has, so
  /// its reading stays.
  Future<(String, String)> _adopt(PlannedWork w, ImportPlan plan, TitleWrite t, Stop stop) async {
    // The folder may have changed since, and its titles with it.
    String now(String path) => p.join(_library.root(), p.relative(path, from: plan.root));
    Future<void> write(LocalPart part, Gallery g) async {
      final at = now(part.path);
      if (part.folder) return _writeInfo(at, g);
      await copyArchive(at, await t.archive(at), info: g.encode(), stop: stop);
      await t.finish();
    }

    if (!w.work.series) {
      final part = w.work.parts.single, g = part.hon ?? described(w.work, w.title, id: p.relative(part.path, from: plan.root));
      if (part.hon == null) await write(part, g);
      return (now(part.path), g.key);
    }
    final home = now(w.work.folder!);
    if (w.work.hon case final own?) return (home, own.key);
    final series = described(w.work, w.title, id: _newId());
    for (final (i, part) in w.work.parts.indexed) {
      if (part.hon == null) await write(part, series.chapterOf(w.work.chapters[i]));
    }
    await _writeInfo(home, series);
    return (home, series.key);
  }
}
