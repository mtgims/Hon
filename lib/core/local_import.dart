import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'l10n.dart';
import 'library.dart';
import 'local_works.dart';
import 'models.dart';
import 'naming.dart';
import 'settings.dart';
import 'shelf.dart';
import 'work.dart';

/// What the user picked. [temporary]: copies the system's picker made in [LocalImport.inbox],
/// dropped as they're imported; the user's own files are never changed.
typedef Picked = ({List<String> paths, bool temporary, List<String> skipped});

/// A found title as it will be imported.
class PlannedWork {
  LocalWork work;
  String title;

  /// Unticked ones are left out.
  bool on = true;

  /// The local series its chapters join, instead of making a new one.
  LibraryItem? into;

  /// Already in the library folder: its files stay where they are.
  final bool inPlace;

  /// How many of its chapters, or itself, the library has.
  int there = 0;

  PlannedWork(this.work, {required this.inPlace}) : title = work.title;

  int get count => work.parts.length;
  bool get nothingNew => there >= count;
}

/// What an import will do, for the user to look over and change first.
class ImportPlan extends ChangeNotifier {
  final Library _library;
  final Shelf _shelf;
  final Picked picked;
  final List<PlannedWork> works;
  final List<({String name, String why})> refused;

  /// The library categories its titles go in.
  List<String> categories = [];

  ImportPlan._(this._library, this._shelf, this.picked, FoundWorks found)
      : works = [],
        refused = [...found.refused, for (final n in picked.skipped) (name: n, why: tr('{format} files aren\'t supported', {'format': p.extension(n).replaceFirst('.', '').toUpperCase()}))] {
    for (final w in found.works) {
      final inside = _inside(w);
      // In the library folder a series is a folder of chapters. Anything else there is left as
      // the titles it already is.
      if (inside && w.series && !_laidOut(w)) {
        works.addAll([for (final x in w.parts) _plan(LocalWork.single(x), inPlace: true)]);
      } else {
        works.add(_plan(w, inPlace: inside));
      }
    }
  }

  bool _inside(LocalWork w) {
    final root = p.canonicalize(_library.root());
    return w.parts.every((x) => p.isWithin(root, p.canonicalize(x.path)));
  }

  static bool _laidOut(LocalWork w) => w.folder != null && w.parts.every((x) => p.equals(p.dirname(x.path), w.folder!));

  PlannedWork _plan(LocalWork w, {required bool inPlace}) {
    final x = PlannedWork(w, inPlace: inPlace);
    if (w.series && !inPlace) {
      final own = w.hon?.seriesKey;
      x.into = _library.items.where((i) => i.isSeries && (own == null ? i.gallery.source == 'local' && _same(i.gallery.title, w.title) : i.gallery.key == own)).firstOrNull;
    }
    _look(x);
    x.on = !x.nothingNew;
    return x;
  }

  static bool _same(String a, String b) => a.trim().toLowerCase() == b.trim().toLowerCase();

  void _look(PlannedWork x) {
    final w = x.work;
    if (x.inPlace) {
      final path = w.series ? w.folder! : w.parts.single.path;
      x.there = _library.items.any((i) => p.equals(i.path, path) && _shelf.contains(i.gallery)) ? x.count : 0;
      return;
    }
    if (!w.series) {
      final own = w.parts.single.hon;
      x.there = own != null
          ? (_library.byKey.containsKey(own.key) ? 1 : 0)
          : _library.items.any((i) => !i.isSeries && i.gallery.source == 'local' && _same(i.gallery.title, x.title) && i.gallery.pages == w.parts.single.pages)
              ? 1
              : 0;
      return;
    }
    x.there = w.chapters.length - _missing(x).length;
  }

  /// The chapters of [x] its series doesn't have.
  static List<(LocalPart, Chapter)> _missing(PlannedWork x) {
    final have = {for (final c in x.into?.chapters ?? const <LibraryItem>[]) c.gallery.chapter.toLowerCase()};
    return [for (final (i, c) in x.work.chapters.indexed) if (!have.contains(c.id.toLowerCase())) (x.work.parts[i], c)];
  }

  Iterable<PlannedWork> get chosen => works.where((w) => w.on && (w.title.trim().isNotEmpty));

  void toggle(PlannedWork w) => _change(() => w.on = !w.on);

  void rename(PlannedWork w, String title) => _change(() {
        w.title = title.trim();
        _look(w);
      });

  /// The local series [w]'s chapters can go to.
  List<LibraryItem> seriesFor(PlannedWork w) => !w.work.series || w.inPlace || w.work.hon != null
      ? const []
      : ([for (final i in _library.items) if (i.isSeries && i.gallery.source == 'local') i]
        ..sort((a, b) => naturalCompare(a.gallery.title, b.gallery.title)));

  void putInto(PlannedWork w, LibraryItem? series) => _change(() {
        w.into = series;
        _look(w);
        w.on = !w.nothingNew;
      });

  /// A series that is really several titles.
  void split(PlannedWork w) => _change(() {
        final i = works.indexOf(w);
        works
          ..removeAt(i)
          ..insertAll(i, [for (final x in w.work.parts) _plan(LocalWork.single(x), inPlace: w.inPlace)]);
      });

  /// Titles that can become one series: not Hon's own downloads, nor in the library folder.
  static bool joins(PlannedWork w) => !w.inPlace && w.work.hon == null && w.work.parts.every((x) => x.hon == null && x.images.isEmpty);

  void join(List<PlannedWork> list, String title) => _change(() {
        final i = works.indexOf(list.first);
        works.removeWhere(list.contains);
        works.insert(min(i, works.length), _plan(LocalWork.ofSeries(title.trim(), [for (final w in list) ...w.work.parts]), inPlace: false));
      });

  void put(List<String> ids) => _change(() => categories = ids);

  void _change(void Function() f) {
    f();
    notifyListeners();
  }
}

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

/// Brings the user's own files into the library folder: copied, laid out as Hon's downloads are,
/// with their details in an info.json inside. A title shows up once it's whole.
class LocalImport extends ChangeNotifier implements LibraryWriter {
  LocalImport(this._library, this._shelf, this._settings, this._dir);
  final Library _library;
  final Shelf _shelf;
  final Settings _settings;

  /// In the cache. Null when nothing is written.
  final String? _dir;

  /// Runs before the first write to the library (Android's `.nomedia`).
  Future<void> Function()? beforeWrite;

  /// Whether there's a [run] to show: apart from its progress, which the library needn't hear.
  final active = ValueNotifier(false);

  ImportRun? get run => _run;
  ImportRun? _run;
  bool get running => _run != null && !_run!.over;

  /// Where the phones' pickers put their copies.
  Directory get inbox => Directory(p.join(_dir!, 'inbox'));

  // What an import is writing, one path a line, so the next start can drop what a crash left.
  File get _journal => File(p.join(_dir!, 'writing'));
  static const _mark = 'import';

  /// Drops what an import cut short by a crash left behind.
  Future<void> tidy() async {
    final dir = _dir;
    if (dir == null || !await Directory(dir).exists()) return;
    try {
      if (await _journal.exists()) {
        for (final path in await _journal.readAsLines()) {
          await _drop(path);
        }
      }
      await Directory(dir).delete(recursive: true);
    } on FileSystemException {
      // Tried again on the next start.
    }
  }

  /// Deletes [path] only while it's still unfinished: an archive's `.part`, or a folder with an
  /// import's mark.
  static Future<void> _drop(String path) async {
    if (path.endsWith('.part')) {
      if (await File(path).exists()) await File(path).delete();
      return;
    }
    final mark = File(p.join(path, '.incomplete'));
    if (await mark.exists() && await mark.readAsString() == _mark) await Directory(path).delete(recursive: true);
  }

  Future<ImportPlan> look(Picked picked, {Stop? stop}) async {
    final found = await findWorks([for (final x in picked.paths) p.normalize(x)], nameless: picked.temporary ? p.normalize(inbox.path) : null);
    await (stop ?? Stop()).step(_library.known());
    return ImportPlan._(_library, _shelf, picked, found);
  }

  /// The picker's copies, when nothing came of them.
  Future<void> forget(Picked picked) async {
    if (!picked.temporary) return;
    try {
      await inbox.delete(recursive: true);
    } on FileSystemException {
      // Never made, or tidied on the next start.
    }
  }

  void dismiss() {
    if (running) return;
    _run = null;
    active.value = false;
    notifyListeners();
  }

  // Set while held, and while something is being written.
  Completer<void>? _free, _busy;
  int _holds = 0;

  /// What is being copied is finished first: a phone's picked files are gone once copied, so it
  /// couldn't start over.
  @override
  Future<void> hold() async {
    _holds++;
    _free ??= Completer();
    await _busy?.future;
  }

  @override
  void release() {
    if (--_holds > 0) return;
    _free?.complete();
    _free = null;
  }

  void _rest() {
    _busy?.complete();
    _busy = null;
  }

  /// Waits while held, then for the library as it is now.
  Future<void> _turn() async {
    _rest();
    while (_free != null) {
      await _free!.future;
    }
    _busy = Completer();
    await _library.known();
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
    final run = _run = ImportRun(works.length, works.fold(0, (n, w) => n + (w.inPlace ? 0 : w.work.bytes)));
    _told = 0;
    active.value = true;
    notifyListeners();
    final made = <({String path, PlannedWork work})>[];
    final since = Stopwatch()..start();
    Future<void> show() async {
      if (made.isEmpty) return;
      final now = [...made];
      made.clear();
      since.reset();
      await _library.scan(only: {for (final m in now) m.path});
      await _shelve(now, plan.categories);
      run.imported += now.length;
    }

    try {
      await _turn();
      run.stop.check();
      if (beforeWrite case final before?) await run.stop.step(before());
      for (final w in works) {
        // A series takes more chapters as it is by now: moved, or with others from this import.
        if (_free != null || w.into != null) await show();
        if (_free != null) await _turn();
        run.stop.check();
        if (w.into case final s?) w.into = _library.byKey[s.gallery.key];
        run.title = w.title;
        notifyListeners();
        final before = run.copied;
        try {
          made.add((path: await _bring(w, run.stop, temporary: plan.picked.temporary), work: w));
        } on Stopped {
          rethrow;
        } on Exception catch (e) {
          run.failed.add((name: w.title, why: _why(e)));
          // Every other title would fail the same way.
          if (_full(e)) break;
        }
        run.done++;
        if (!w.inPlace) _moved(before + w.work.bytes - run.copied);
        if (since.elapsed > const Duration(seconds: 2)) await show();
      }
    } on Stopped {
      // What was finished is kept.
    } on Exception catch (e) {
      run.failed.add((name: run.title.isEmpty ? _library.root() : run.title, why: _why(e)));
    } finally {
      try {
        await show();
        await forget(plan.picked);
      } finally {
        _rest();
      }
      run.over = true;
      if (run.failed.isEmpty) {
        _run = null;
        active.value = false;
      }
      notifyListeners();
    }
    return run;
  }

  Future<void> _shelve(List<({String path, PlannedWork work})> made, List<String> categories) async {
    final add = <Gallery>[];
    for (final (:path, :work) in made) {
      final it = _library.items.where((i) => i.path == path).firstOrNull;
      if (it == null) continue;
      add.add(it.gallery);
      if (work.into != null && _shelf.contains(it.gallery)) await _shelf.refresh(it.gallery, news: false);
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

  static Gallery _described(PlannedWork w, {required String id}) {
    final c = w.work.comic;
    return Gallery(
      source: 'local',
      id: id,
      title: w.title.trim(),
      url: w.work.series ? '' : c?.web ?? '',
      description: c?.summary ?? '',
      posted: c?.date,
      tags: [...?c?.tags],
      kind: w.work.series ? 'series' : 'gallery',
      pages: w.work.series ? 0 : w.work.parts.single.pages,
      chapters: [...w.work.chapters],
    );
  }

  /// [w] in the library folder. Returns the title's path there.
  Future<String> _bring(PlannedWork w, Stop stop, {required bool temporary}) async {
    final undo = <Future<void> Function()>[];
    try {
      if (w.inPlace) return await _adopt(w);
      return w.work.series ? await _series(w, stop, undo, temporary) : await _single(w, stop, undo, temporary);
    } catch (_) {
      for (final f in undo.reversed) {
        try {
          await f();
        } on FileSystemException {
          // Dropped on the next start, from the journal.
        }
      }
      rethrow;
    } finally {
      if (await _journal.exists()) await _journal.delete();
    }
  }

  Future<void> _writing(String path) async {
    await _journal.parent.create(recursive: true);
    await _journal.writeAsString('$path\n', mode: FileMode.append, flush: true);
  }

  /// A free path for [g] under the library folder, from the user's folder template.
  Future<String> _place(Gallery g) async {
    final path = p.joinAll([_library.root(), ...expandFolder(_settings.s('dl.folder'), g)]);
    for (var i = 1;; i++) {
      final free = i == 1 ? path : '$path ($i)';
      if (!await FileSystemEntity.isDirectory(free) && !await File(free).exists() && !await File('$free.cbz').exists()) return free;
    }
  }

  /// A folder made for this import, hidden from scans by its mark until it's whole.
  Future<File> _hidden(String path, List<Future<void> Function()> undo) async {
    final parents = <Directory>[];
    for (var d = Directory(p.dirname(path)); p.isWithin(_library.root(), d.path) && !await d.exists(); d = d.parent) {
      parents.insert(0, d);
    }
    await _writing(path);
    undo.add(() async {
      await _drop(path);
      for (final d in parents.reversed) {
        if (await d.exists() && await d.list().isEmpty) await d.delete();
      }
    });
    await Directory(path).create(recursive: true);
    final mark = File(p.join(path, '.incomplete'));
    await mark.writeAsString(_mark);
    return mark;
  }

  Future<String> _single(PlannedWork w, Stop stop, List<Future<void> Function()> undo, bool temporary) async {
    final part = w.work.parts.single;
    final own = part.hon;
    final g = own ?? _described(w, id: _newId());
    final to = await _place(g);
    // One path for archives too, so nothing half-copied is ever beside the user's titles.
    if (part.folder) {
      final mark = await _hidden(to, undo);
      await _copyFolder(part, to, g, stop, temporary);
      stop.check();
      await mark.delete();
      return to;
    }
    final file = '$to.cbz.part';
    await _writing(file);
    undo.add(() => _drop(file));
    await Directory(p.dirname(file)).create(recursive: true);
    await _copyArchive(part, file, own == null ? g : null, stop, temporary);
    stop.check();
    await File(file).rename('$to.cbz');
    return '$to.cbz';
  }

  Future<String> _series(PlannedWork w, Stop stop, List<Future<void> Function()> undo, bool temporary) async {
    final into = w.into, own = w.work.hon;
    final adding = ImportPlan._missing(w);
    final Gallery series;
    if (into != null) {
      series = own != null ? into.gallery : _joined(into.gallery, [for (final (_, c) in adding) c]);
    } else {
      series = own ?? _described(w, id: _newId());
      if (series.chapters.isEmpty) series.chapters = [...w.work.chapters];
    }
    final home = into?.path ?? await _place(series);
    final whole = into == null ? await _hidden(home, undo) : null;
    if (w.work.art case final art? when into == null) await File(art).copy(p.join(home, 'cover${p.extension(art).toLowerCase()}'));
    final numbers = {for (final c in series.chapters) c.id: c};
    final finish = <Future<void> Function()>[];
    final taken = <String>{};
    for (final (part, c) in adding) {
      stop.check();
      final g = part.hon ?? series.chapterOf(numbers[c.id] ?? c);
      var to = p.join(home, part.name);
      for (var i = 2; !taken.add(to.toLowerCase()) || await FileSystemEntity.isDirectory(to) || await File('$to.cbz').exists(); i++) {
        to = p.join(home, '${part.name} ($i)');
      }
      if (part.folder) {
        final mark = await _hidden(to, undo);
        await _copyFolder(part, to, g, stop, temporary);
        finish.add(mark.delete);
      } else {
        final file = '$to.cbz.part';
        await _writing(file);
        undo.add(() => _drop(file));
        await _copyArchive(part, file, part.hon == null ? g : null, stop, temporary);
        finish.add(() => File(file).rename('$to.cbz'));
      }
    }
    // From here on it's only renames: a stop now is too late to leave anything half done.
    stop.check();
    for (final f in finish) {
      await f();
    }
    if (into == null || own == null) await _writeInfo(home, series);
    await whole?.delete();
    return home;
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

  Future<void> _copyFolder(LocalPart part, String to, Gallery g, Stop stop, bool temporary) async {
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
      final copy = await File(path).copy(p.join(to, name));
      _moved(await copy.length());
      if (temporary) await File(path).delete();
    }
    await _writeInfo(to, g);
  }

  /// [g]: the details to put inside, or null to keep the archive's own.
  Future<void> _copyArchive(LocalPart part, String to, Gallery? g, Stop stop, bool temporary) async {
    await copyArchive(part.path, to, info: g?.encode(), stop: stop, onBytes: _moved);
    if (temporary) await File(part.path).delete();
  }

  /// A title already in the library folder: its details go in where it is, under the id it has, so
  /// its reading stays.
  Future<String> _adopt(PlannedWork w) async {
    Future<void> write(LocalPart part, Gallery g) async {
      if (part.folder) return _writeInfo(part.path, g);
      final tmp = '${part.path}.part';
      await _writing(tmp);
      try {
        await copyArchive(part.path, tmp, info: g.encode(), stop: Stop());
        await File(tmp).rename(part.path);
      } finally {
        if (await File(tmp).exists()) await File(tmp).delete();
      }
    }

    if (!w.work.series) {
      final part = w.work.parts.single;
      if (part.hon == null) await write(part, _described(w, id: p.relative(part.path, from: _library.root())));
      return part.path;
    }
    final home = w.work.folder!;
    if (w.work.hon != null) return home;
    final series = _described(w, id: _newId());
    for (final (i, part) in w.work.parts.indexed) {
      if (part.hon == null) await write(part, series.chapterOf(w.work.chapters[i]));
    }
    await _writeInfo(home, series);
    return home;
  }
}

const _chunk = 1 << 20;

/// Copies the archive [src] to [to] with [info] as its info.json (as it is when null). Its pages
/// are copied as they're stored; only an archive that has an info.json already, or one too big
/// for the plain format, is packed again.
Future<void> copyArchive(String src, String to, {String? info, required Stop stop, void Function(int bytes)? onBytes}) async {
  final from = await File(src).open();
  RandomAccessFile? out;
  try {
    final size = await from.length();
    final end = info == null ? null : await _directoryOf(from, size);
    if (info != null && end == null) {
      await _repack(src, to, info);
      onBytes?.call(size);
      return;
    }
    out = await File(to).open(mode: FileMode.write);
    await from.setPosition(0);
    for (var left = end?.offset ?? size; left > 0;) {
      stop.check();
      final b = await from.read(min(left, _chunk));
      if (b.isEmpty) throw FormatException(tr('This archive is damaged'));
      await out.writeFrom(b);
      left -= b.length;
      onBytes?.call(b.length);
    }
    if (end != null) await out.writeFrom(_tail(utf8.encode(info!), end));
    await out.flush();
  } finally {
    await from.close();
    await out?.close();
  }
}

typedef _Directory = ({int offset, int count, Uint8List bytes});

/// A plain archive's list of files; null when [copyArchive] can't add to it.
Future<_Directory?> _directoryOf(RandomAccessFile f, int size) async {
  final tail = min(size, 22 + 0xFFFF);
  await f.setPosition(size - tail);
  final b = await f.read(tail), d = ByteData.sublistView(b);
  for (var i = b.length - 22; i >= 0; i--) {
    if (d.getUint32(i, Endian.little) != 0x06054b50 || i + 22 + d.getUint16(i + 20, Endian.little) != b.length) continue;
    final count = d.getUint16(i + 10, Endian.little), length = d.getUint32(i + 12, Endian.little), offset = d.getUint32(i + 16, Endian.little);
    if (d.getUint16(i + 4, Endian.little) != 0 || d.getUint16(i + 8, Endian.little) != count) return null;
    // 0xFFFF and 0xFFFFFFFF send readers to the big format's own list.
    if (count >= 0xFFFE || offset >= 0xF0000000 || offset + length != size - tail + i) return null;
    await f.setPosition(offset);
    final list = await f.read(length), l = ByteData.sublistView(list);
    var at = 0;
    for (var n = 0; n < count; n++) {
      if (at + 46 > list.length || l.getUint32(at, Endian.little) != 0x02014b50) return null;
      final name = l.getUint16(at + 28, Endian.little), next = at + 46 + name + l.getUint16(at + 30, Endian.little) + l.getUint16(at + 32, Endian.little);
      if (next > list.length) return null;
      if (utf8.decode(Uint8List.sublistView(list, at + 46, at + 46 + name), allowMalformed: true).toLowerCase() == 'info.json') return null;
      at = next;
    }
    return at == list.length ? (offset: offset, count: count, bytes: list) : null;
  }
  return null;
}

/// info.json, then the archive's list of files with it added.
Uint8List _tail(List<int> info, _Directory dir) {
  final name = ascii.encode('info.json'), crc = getCrc32(info);
  final out = BytesBuilder(copy: false);
  void u16(int v) => out.add([v & 0xFF, v >> 8 & 0xFF]);
  void u32(int v) => out.add([v & 0xFF, v >> 8 & 0xFF, v >> 16 & 0xFF, v >> 24 & 0xFF]);
  void same() {
    u16(20); // version needed
    u16(0x800); // UTF-8
    u16(0); // stored
    u16(0);
    u16(0x21); // 1980-01-01, the format's first day
    u32(crc);
    u32(info.length);
    u32(info.length);
    u16(name.length);
    u16(0);
  }

  u32(0x04034b50);
  same();
  out
    ..add(name)
    ..add(info);
  final at = dir.offset + out.length;
  out.add(dir.bytes);
  u32(0x02014b50);
  u16(20);
  same();
  u16(0);
  u16(0);
  u16(0);
  u32(0);
  u32(dir.offset);
  out.add(name);
  final length = dir.offset + out.length - at;
  u32(0x06054b50);
  u16(0);
  u16(0);
  u16(dir.count + 1);
  u16(dir.count + 1);
  u32(length);
  u32(at);
  u16(0);
  return out.takeBytes();
}

Future<void> _repack(String src, String to, String info) => Isolate.run(() {
      final enc = ZipFileEncoder()..create(to);
      try {
        for (final z in archivePages(src)) {
          final b = readZipPage(z);
          enc.addArchiveFile(ArchiveFile.noCompress(z.name, b.length, b));
        }
        final json = utf8.encode(info);
        enc.addArchiveFile(ArchiveFile.noCompress('info.json', json.length, json));
      } finally {
        enc.closeSync();
      }
    });
