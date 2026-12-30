import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'work.dart';

/// The one way to write in the library's folder. Titles are written side by side, except two
/// writes to one series, which take turns; while the folder itself changes nothing else writes.
class LibraryWrites {
  /// [journal]: what is being written, so the next start can drop what a crash left. Null when
  /// nothing outlives the run.
  LibraryWrites([this._journal]);
  final File? _journal;

  /// Runs before a write makes anything in the folder (Android's `.nomedia`).
  Future<void> Function()? prepare;

  /// Throws while the folder isn't there, before a write starts and again before it makes anything:
  /// with its drive out, its path would be made again on another disk.
  Future<void> Function()? check;

  /// Told when the folder can be written to again.
  void Function()? onOpen;

  /// Deletes what waits to be, before the folder changes. Null when nothing does.
  Future<void>? Function()? settle;

  Completer<void>? _shut;
  final _running = <TitleWrite, Future<void>>{};
  final _turns = <String, Completer<void>>{};
  final _claims = <String, TitleWrite>{};
  Future<void> _wholes = Future.value();

  /// False while the folder itself changes or waits to.
  bool get open => _shut == null;

  /// Writes a title in [f]; what it staged and didn't finish is gone afterwards. [series]: whose
  /// files it touches, one write at a time. A write that can wait long says in [giveWay] how it
  /// stops when the folder is about to change; any other is waited for.
  ///
  /// Not to be called within [f] or [whole]: it would wait for itself.
  Future<T> title<T>(Future<T> Function(TitleWrite w) f, {String? series, Stop? stop, void Function()? giveWay}) async {
    while (true) {
      stop?.check();
      final before = _shut ?? _turns[series];
      if (before == null) break;
      await _orStop(before.future, stop);
    }
    final w = TitleWrite._(this, stop, giveWay), done = Completer<void>();
    _running[w] = done.future;
    if (series != null) _turns[series] = done;
    try {
      await check?.call();
      return await f(w);
    } finally {
      try {
        await w._end();
      } finally {
        _running.remove(w);
        _claims.removeWhere((_, by) => by == w);
        if (series != null) _turns.remove(series);
        done.complete();
      }
    }
  }

  /// Changes the folder itself in [f], once nothing else writes there.
  Future<T> whole<T>(Future<T> Function() f) async {
    if (settle?.call() case final gone?) await gone;
    final before = _wholes, done = Completer<void>();
    _wholes = done.future;
    _shut ??= Completer();
    for (final w in _running.keys) {
      w._giveWay?.call();
    }
    try {
      await before;
      await Future.wait([..._running.values]);
      return await f();
    } finally {
      done.complete();
      if (identical(_wholes, done.future)) {
        _shut!.complete();
        _shut = null;
        onOpen?.call();
      }
    }
  }

  static Future<void> _orStop(Future<void> f, Stop? stop) async {
    final either = Completer<void>();
    void go([Object? _]) => either.isCompleted ? null : either.complete();
    final off = stop?.onStop(go);
    unawaited(f.then(go));
    await either.future;
    off?.call();
  }

  static String _place(String path) => p.normalize(path).toLowerCase();

  /// Whether another write than [by] fills [path] (without an archive's extension).
  bool claimed(String path, TitleWrite by) => switch (_claims[_place(path)]) { null => false, final w => w != by };

  static const _mark = 'import';
  final _unfinished = <String>{};
  Future<void> _saving = Future.value();

  /// Before [path] is made. What's done with stays listed until nothing is being made: dropping
  /// it again does nothing.
  Future<void> _begun(String path) {
    _unfinished.add(path);
    return _write((journal) async {
      await journal.parent.create(recursive: true);
      await journal.writeAsString('$path\n', mode: FileMode.append, flush: true);
    });
  }

  Future<void> _over(Iterable<String> paths) async {
    _unfinished.removeAll(paths.toList());
    if (_unfinished.isNotEmpty) return;
    await _write((journal) async {
      if (_unfinished.isEmpty && await journal.exists()) await journal.delete();
    });
  }

  Future<void> _write(Future<void> Function(File journal) f) {
    final journal = _journal;
    if (journal == null) return Future.value();
    final saved = _saving.then((_) => f(journal));
    _saving = saved.then((_) {}, onError: (Object _) {});
    return saved;
  }

  /// Drops what writes cut off by a crash left behind.
  Future<void> tidy() async {
    final journal = _journal;
    if (journal == null || !await journal.exists()) return;
    try {
      for (final path in await journal.readAsLines()) {
        await _drop(path);
      }
      await journal.delete();
    } on FileSystemException {
      // Tried again on the next start.
    }
  }

  /// Deletes [path] only while it's unfinished: an archive's `.part`, or a folder with the mark.
  static Future<void> _drop(String path) async {
    if (path.endsWith('.part')) {
      if (await File(path).exists()) await File(path).delete();
      return;
    }
    final mark = File(p.join(path, '.incomplete'));
    if (await mark.exists() && await mark.readAsString() == _mark) await Directory(path).delete(recursive: true);
  }
}

/// One title's write. What it makes stays hidden from the library until [finish].
class TitleWrite {
  TitleWrite._(this._all, this._stop, this._giveWay);
  final LibraryWrites _all;
  final Stop? _stop;
  final void Function()? _giveWay;
  final _staged = <({String path, String? becomes})>[];
  final _made = <Directory>[];

  /// Keeps [path] from other writes until this one ends. False when one has it.
  bool claim(String path) {
    if (_all.claimed(path, this)) return false;
    _all._claims[LibraryWrites._place(path)] = this;
    return true;
  }

  Future<void> prepare() async {
    await _all.check?.call();
    await _all.prepare?.call();
  }

  Future<void> _begin(String path, {String? becomes}) async {
    await prepare();
    await _all._begun(path);
    _staged.add((path: path, becomes: becomes));
    for (var d = Directory(p.dirname(path)); !await d.exists(); d = d.parent) {
      _made.add(d);
    }
    await Directory(p.dirname(path)).create(recursive: true);
  }

  /// Where to write the archive that is [path] once finished, instead of any there now.
  Future<String> archive(String path) async {
    await _begin('$path.part', becomes: path);
    return '$path.part';
  }

  /// A new folder at [path], which scans pass over until it's finished.
  Future<void> folder(String path) async {
    await _begin(path);
    await Directory(path).create();
    await File(p.join(path, '.incomplete')).writeAsString(LibraryWrites._mark);
  }

  /// Shows what was made, the first last: a series after its chapters. Only renames, so a stop
  /// from here on is too late.
  Future<void> finish() async {
    _stop?.check();
    final paths = [for (final x in _staged) x.path];
    while (_staged.isNotEmpty) {
      final (:path, :becomes) = _staged.last;
      becomes == null ? await File(p.join(path, '.incomplete')).delete() : await File(path).rename(becomes);
      _staged.removeLast();
    }
    await _all._over(paths);
    _made.clear();
  }

  Future<void> _end() async {
    for (final (:path, becomes: _) in _staged.reversed) {
      try {
        await LibraryWrites._drop(path);
        await _all._over([path]);
      } on FileSystemException {
        // Stays in the journal, for the next start.
      }
    }
    for (final d in _made) {
      try {
        if (await d.exists() && await d.list().isEmpty) await d.delete();
      } on FileSystemException {
        // An empty folder harms nothing.
      }
    }
  }
}
