import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'disk.dart';
import 'library_item.dart';
import 'local_pages.dart';
import 'models.dart';

/// What was read from one place in the library's folder: a series' folder, one with pages, or an
/// archive. Items are made from it the same way whether it was just read or comes from the index.
@immutable
class Fact {
  final String path;

  /// The series' folder, for one of its chapters; empty otherwise.
  final String series;
  final FactKind kind;

  /// What the files looked like, so they aren't read again until they change; empty when they
  /// always are.
  final String stamp;

  /// Not written to moments before it was read. A storage that keeps times to 2 s can't tell
  /// a change right after from none, so only a settled stamp is trusted in another run.
  final bool settled;
  final DateTime added;
  final int pages;
  final String? info; // info.json as it is on disk
  final String? art;
  final ZipPage? first;
  const Fact(this.path, this.kind,
      {this.series = '', this.stamp = '', this.settled = true, required this.added, this.pages = 0, this.info, this.art, this.first});
}

enum FactKind { series, folder, archive }

Gallery? _details(Fact f) => switch (f.info) { final info? => Gallery.decode(info), null => null };

/// The item [f] is, in the library at [root]; [g] when its details were read already.
LibraryItem itemOf(Fact f, String root, {Gallery? g}) {
  g ??= _details(f) ??
      Gallery(
          source: 'local',
          id: p.relative(f.path, from: root),
          title: f.kind == FactKind.archive ? p.basenameWithoutExtension(f.path) : p.basename(f.path),
          pages: f.pages);
  // It holds pages, whatever its info.json says.
  if (g.isSeries) g.kind = 'gallery';
  return LibraryItem(g, f.path, f.added, first: f.first, stamp: f.stamp, isArchive: f.kind == FactKind.archive);
}

/// The series [f] is, dated by its [chapters], so saving the cover later doesn't make it look
/// newly added. They're sorted unless some are only stubs, with no details to sort by yet.
LibraryItem seriesOf(Fact f, List<LibraryItem> chapters, {Gallery? g}) {
  g ??= _details(f) ?? Gallery(source: 'local', id: p.basename(f.path), title: p.basename(f.path), kind: 'series');
  if (!chapters.any((c) => c.unchanged)) sortChapters(chapters, g);
  return LibraryItem(g, f.path, chapters.map((c) => c.added).reduce((a, b) => a.isAfter(b) ? a : b),
      art: f.art == null ? null : File(f.art!), chapters: chapters, stamp: f.stamp, isArchive: false);
}

/// What the library already knows about a path: [chapters] is how many a series has, -1 for
/// anything else.
typedef Known = ({String stamp, String series, int chapters});

/// What a scan found different from what was known. Anything known and in neither list is as it was.
class ScanResult {
  /// New or changed. In a changed series, the chapters that aren't are [LibraryItem.unchanged] stubs.
  final List<LibraryItem> changed;

  /// The titles no longer there, by path.
  final Set<String> gone;
  final List<Fact> read;

  /// Known paths, chapters' too, that weren't found. Empty when some folder couldn't be listed:
  /// what's in it may still be there.
  final Set<String> lost;

  /// Where the library's own folder isn't, though titles are known in it. Nothing in it is in the
  /// other lists.
  final FolderAway? away;
  const ScanResult(this.changed, this.gone, this.read, this.lost, this.away);
}

/// How a folder with known titles is away: gone with the drive it's on ([drive]), not there
/// ([missing]), or [empty], as the place of a drive is while it's out.
enum FolderAway { drive, missing, empty }

/// Whether the folder [path], known to have titles, is away now.
Future<FolderAway?> folderAway(String path) async {
  try {
    await for (final e in Directory(path).list(followLinks: false)) {
      if (!p.basename(e.path).startsWith('.')) return null;
    }
    return FolderAway.empty;
  } on FileSystemException {
    return await Directory(p.dirname(path)).exists() ? FolderAway.missing : FolderAway.drive;
  }
}

/// Compares the folders [roots] with what's [known], on isolates of its own. With [only], just those
/// paths. [fresh] reads everything again. [own] is the library's folder now; [emptied]: it's meant to
/// have none of the titles known in it.
Future<ScanResult> scanFolders(List<String> roots, Map<String, Known> known, {required String own, List<String>? only, bool fresh = false, bool emptied = false}) =>
    Isolate.run(() => _Scan(roots, known, only, fresh, own, emptied).run());

typedef _Task = ({String path, String root, int depth, String series, bool archive, Known? known});

sealed class _Look {
  const _Look();
}

class _Same extends _Look {
  final DateTime added;
  const _Same(this.added);
}

class _Item extends _Look {
  final Fact fact;
  final Gallery? details;
  const _Item(this.fact, this.details);
}

class _Folder extends _Look {
  final List<String> folders, archives;
  final _Item? pages;
  const _Folder(this.folders, this.archives, this.pages);
}

class _Series extends _Look {
  final List<String> folders, archives;

  /// Null when its details are the known ones.
  final _Item? read;
  const _Series(this.folders, this.archives, this.read);
}

class _Unreadable extends _Look {
  const _Unreadable();
}

class _Scan {
  final List<String> roots;
  final Map<String, Known> known;
  final List<String>? only;
  final bool fresh, emptied;
  final String own;
  _Scan(this.roots, this.known, this.only, this.fresh, this.own, this.emptied);

  final _changed = <LibraryItem>[], _read = <Fact>[];
  final _titles = <String>{}, _seen = <String>{};
  final _series = <String, (_Task, _Series, List<LibraryItem>)>{};
  var _sure = true;

  /// Folders and archives that couldn't be read: what's known in them may still be there.
  final _unread = <String>{};

  _Task _task(String path, String root, int depth, {String series = '', bool archive = false}) =>
      (path: path, root: root, depth: depth, series: series, archive: archive, known: fresh ? null : known[path]);

  Future<ScanResult> run() async {
    var tasks = <_Task>[];
    for (final root in roots) {
      if (only == null) {
        tasks.add(_task(root, root, 0));
        continue;
      }
      for (final path in only!) {
        if (!p.isWithin(root, path)) continue;
        // As the whole scan would find it on its way down from the root.
        final depth = p.split(p.relative(path, from: root)).length;
        final type = FileSystemEntity.typeSync(path);
        if (type == FileSystemEntityType.directory) {
          tasks.add(_task(path, root, depth));
        } else if (type == FileSystemEntityType.file && isArchiveFile(path)) {
          tasks.add(_task(path, root, depth, archive: true));
        }
      }
    }
    while (tasks.isNotEmpty) {
      final looks = await _lookAll(tasks), next = <_Task>[];
      for (final (i, t) in tasks.indexed) {
        _take(t, looks[i], next);
      }
      tasks = next;
    }
    for (final MapEntry(key: path, value: (task, look, chapters)) in _series.entries) {
      if (chapters.isNotEmpty) _finish(path, task, look, chapters);
    }
    // Now, not at the start: a drive can be taken out halfway.
    final aways = <String>{};
    FolderAway? away;
    for (final root in {own, ...roots}) {
      if (!known.keys.any((x) => p.isWithin(root, x))) continue;
      final how = await folderAway(root);
      // An old folder is left empty, or goes, once its titles were brought.
      if (how == null || (root == own ? emptied : how != FolderAway.drive)) continue;
      aways.add(root);
      if (root == own) away = how;
    }
    bool there(String path) => aways.isEmpty || !_under(aways, path);
    final gave = emptied && !aways.contains(own);
    if (gave) _unread.removeWhere((x) => p.equals(x, own) || p.isWithin(own, x));
    final places = only == null ? null : {for (final x in only!) p.normalize(x)};
    bool looked(String path) => places == null || _under(places, path);
    return ScanResult(
      [for (final i in _changed) if (there(i.path)) i],
      {
        for (final MapEntry(:key, :value) in known.entries)
          if (value.series.isEmpty && !_titles.contains(key) && looked(key) && there(key) && (_unread.isEmpty || !_under(_unread, key))) key,
      },
      [for (final f in _read) if (there(f.path)) f],
      {if (_sure || gave) for (final path in known.keys) if (!_seen.contains(path) && looked(path) && there(path)) path},
      away,
    );
  }

  void _take(_Task t, _Look? look, List<_Task> next) {
    switch (look) {
      case null:
        break;
      case _Unreadable():
        _sure = false;
        // A folder of the library's that isn't there is told apart at the end.
        if (t.depth > 0) _unread.add(t.path);
      case _Same(:final added):
        _seen.add(t.path);
        if (t.series.isEmpty) {
          _titles.add(t.path);
        } else {
          _series[t.series]!.$3.add(LibraryItem.unchanged(t.path, added, t.known!.stamp));
        }
      case _Item():
        _add(t, look);
      case _Folder(:final folders, :final archives, :final pages):
        if (t.depth < 8) next.addAll([for (final f in folders) _task(f, t.root, t.depth + 1)]);
        next.addAll([for (final f in archives) _task(f, t.root, t.depth + 1, archive: true)]);
        if (pages != null) _add(t, pages);
      case _Series(:final folders, :final archives):
        _series[t.path] = (t, look, []);
        next.addAll([
          for (final f in folders) _task(f, t.root, t.depth + 1, series: t.path),
          for (final f in archives) _task(f, t.root, t.depth + 1, series: t.path, archive: true),
        ]);
    }
  }

  void _add(_Task t, _Item look) {
    final it = itemOf(look.fact, t.root, g: look.details);
    _seen.add(t.path);
    _read.add(look.fact);
    if (t.series.isEmpty) {
      _titles.add(t.path);
      _changed.add(it);
    } else {
      _series[t.series]!.$3.add(it);
    }
  }

  void _finish(String path, _Task t, _Series look, List<LibraryItem> chapters) {
    var read = look.read;
    if (read == null) {
      if (chapters.length == t.known!.chapters && chapters.every((c) => c.unchanged)) {
        _seen.add(path);
        _titles.add(path);
        return;
      }
      if (_look((path: t.path, root: t.root, depth: t.depth, series: '', archive: false, known: null)) case _Series(read: final again?)) {
        read = again;
      } else {
        // It changed since its folder was listed: the next scan finds it as it is then.
        _sure = false;
        return;
      }
    }
    _seen.add(path);
    _titles.add(path);
    _read.add(read.fact);
    _changed.add(seriesOf(read.fact, chapters, g: read.details));
  }

  /// Whether [path] is one of [places] or in one. Its folders are looked up, not every place compared:
  /// a big import reads hundreds of places in a library of thousands.
  static bool _under(Set<String> places, String path) {
    for (var x = p.normalize(path);;) {
      if (places.contains(x)) return true;
      final up = p.dirname(x);
      if (up == x) return false;
      x = up;
    }
  }
}

/// Phone storage answers several readers at once much faster than one after another.
Future<List<_Look?>> _lookAll(List<_Task> tasks) async {
  final n = min(4, Platform.numberOfProcessors);
  if (n == 1 || tasks.length < 64) return [for (final t in tasks) _look(t)];
  final parts = await Future.wait([for (var i = 0; i < n; i++) _lookAway([for (var j = i; j < tasks.length; j += n) tasks[j]])]);
  return [for (var j = 0; j < tasks.length; j++) parts[j % n][j ~/ n]];
}

// Top level, so the closure sent to the isolate captures nothing else.
Future<List<_Look?>> _lookAway(List<_Task> tasks) => Isolate.run(() => [for (final t in tasks) _look(t)]);

/// What's at [t], or null for nothing to list.
_Look? _look(_Task t) {
  try {
    return t.archive ? _archive(t) : _folder(t);
  } on FileSystemException {
    return const _Unreadable();
  }
}

String _stampOf(FileStat s) => s.type == FileSystemEntityType.notFound ? '-' : '${s.modified.microsecondsSinceEpoch}:${s.size}';

bool _settled(Iterable<FileStat> all) {
  final now = DateTime.now();
  return all.every((s) => s.type == FileSystemEntityType.notFound || now.difference(s.modified).abs() > const Duration(seconds: 3));
}

String? _text(File f) {
  try {
    return readText(f);
  } on FileSystemException {
    return null;
  }
}

/// Listed again only when the folder or its info.json changed (a page or the .incomplete mark
/// coming or going changes the folder). In a series each folder of pages is a chapter, and
/// anything deeper is ignored.
_Look? _folder(_Task t) {
  final infoFile = File(p.join(t.path, 'info.json'));
  final dir = FileStat.statSync(t.path), info = infoFile.statSync();
  final stamp = '${_stampOf(dir)} ${_stampOf(info)}';
  final known = switch (t.known) { final k? when k.series == t.series && k.stamp.isNotEmpty => k, _ => null };
  if (known != null && known.chapters < 0 && known.stamp == stamp) return _Same(dir.modified);

  var images = 0, pictures = 0;
  final folders = <String>[], archives = <String>[];
  String? art;
  for (final e in Directory(t.path).listSync(followLinks: false)) {
    if (p.basename(e.path) == '.incomplete') return null;
    if (e is Directory) {
      folders.add(e.path);
    } else if (e is File) {
      if (isImage(e.path)) {
        images++;
        if (isSeriesArt(e.path)) {
          art ??= e.path;
        } else {
          pictures++;
        }
      }
      if (isArchiveFile(e.path)) archives.add(e.path);
    }
  }

  String? text;
  Gallery? g;
  if (t.depth > 0 && info.type != FileSystemEntityType.notFound && (images > 0 || t.series.isEmpty)) {
    final own = '${_stampOf(info)} $art';
    final mayBeSeries = t.series.isEmpty && pictures == 0;
    if (mayBeSeries && known != null && known.chapters >= 0 && known.stamp == own) return _Series(folders, archives, null);
    text = _text(infoFile);
    g = text == null ? null : Gallery.decode(text);
    if (mayBeSeries && g != null && g.isSeries) {
      final fact = Fact(t.path, FactKind.series, stamp: own, settled: _settled([info]), added: dir.modified, info: text, art: art);
      return _Series(folders, archives, _Item(fact, g));
    }
  }
  final pages = images == 0 || t.depth == 0
      ? null
      : _Item(
          Fact(t.path, FactKind.folder,
              series: t.series,
              // What's in its folders can change without changing it.
              stamp: t.series.isNotEmpty || folders.isEmpty && archives.isEmpty ? stamp : '',
              settled: _settled([dir, info]),
              added: dir.modified,
              pages: images,
              info: text),
          g);
  return t.series.isNotEmpty ? pages : _Folder(folders, archives, pages);
}

/// Opened only when the archive changed.
_Look? _archive(_Task t) {
  final src = t.path, stat = FileStat.statSync(src), stamp = _stampOf(stat);
  if (stat.type == FileSystemEntityType.notFound) return null;
  if (t.known case final k? when k.stamp == stamp && k.series == t.series) return _Same(stat.modified);
  ArchiveSummary? sum;
  try {
    sum = archiveSummary(src);
  } on Object {
    sum = null; // unreadable: still listed, by name
  }
  var text = sum?.info;
  var g = text == null ? null : Gallery.decode(text);
  if (g != null) {
    _tidy(src, g, sum!.first);
  } else {
    // Older downloads kept the details beside the archive.
    text = _text(File('$src.json'));
    g = text == null ? null : Gallery.decode(text);
  }
  return _Item(
      Fact(src, FactKind.archive,
          series: t.series, stamp: stamp, settled: _settled([stat]), added: stat.modified, info: text, first: sum?.first),
      g);
}

/// Older versions wrote name.cbz.json and name.cbz.cover beside each CBZ. Only removed when
/// they match the archive exactly.
void _tidy(String src, Gallery inside, ZipPage? first) {
  try {
    final json = File('$src.json');
    if (json.existsSync()) {
      if (Gallery.decode(readText(json))?.key == inside.key) json.deleteSync();
    }
    final cover = File('$src.cover');
    if (first != null && cover.existsSync() && cover.lengthSync() == first.size) {
      if (listEquals(readZipPage(first), readFile(cover))) cover.deleteSync();
    }
  } on Object {
    // Leave anything that can't be checked.
  }
}
