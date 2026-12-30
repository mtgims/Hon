import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'disk.dart';
import 'l10n.dart';
import 'library.dart';
import 'library_scan.dart' show FolderAway, folderAway;
import 'local_pages.dart';
import 'models.dart';
import 'settings.dart';
import 'work.dart';

/// Storage other apps can open too, where the system makes Hon ask for it (Android:
/// lib/platform/storage.dart).
abstract interface class SharedStorage {
  /// Hon's folder in the internal storage.
  Future<String> home();

  Future<bool> allowed();

  /// Asks on the system's own screen. Whether it's allowed now.
  Future<bool> allow();

  /// The folder the user picks, or null when they go back. Throws [UnusableFolder].
  Future<String?> pick();

  Future<void> dateFolders(Map<String, DateTime> dates);
}

/// A picked folder that is no folder on the device's storage (a cloud drive's).
class UnusableFolder implements Exception {
  const UnusableFolder();
  @override
  String toString() => tr("Hon can't use that folder");
}

class BadCopy implements Exception {
  final String path;
  const BadCopy(this.path);
  @override
  String toString() => tr("The copy of {name} isn't the same as the original", {'name': p.basename(path)});
}

class FolderGone implements Exception {
  final String path;
  const FolderGone(this.path);
  @override
  String toString() => tr("Can't find {folder}", {'folder': path});
}

/// A folder read where it is, on a drive that isn't connected.
class NotConnected implements Exception {
  final String folder;
  const NotConnected(this.folder);
  @override
  String toString() => tr('Not connected: {folder}', {'folder': folder});
}

/// An old folder Hon isn't allowed into any more. Android shows it without its files.
class FolderClosed implements Exception {
  final String folder;
  const FolderClosed(this.folder);
  @override
  String toString() => tr("Hon can't open {folder}", {'folder': folder});
}

/// Titles that couldn't be brought, though the others were: [path] is the first.
class NotMoved implements Exception {
  final String path;
  final Object cause;
  const NotMoved(this.path, this.cause);
  @override
  String toString() => '${p.basename(path)}: ${whyFile(cause)}';
}

/// A file error in the system's words.
String whyFile(Object e) => e is FileSystemException ? e.osError?.message ?? e.message : '$e';

/// Where the library is, and bringing it along when that changes. The new folder counts from the
/// start: what isn't there yet waits in [rest], which the library shows too, so a move that is
/// stopped, fails or dies with the app hides nothing and can go on later.
/// How far a move is: [done] from 0 to 1, the titles that are over, and about how long is [left]
/// once there is enough to tell by.
typedef MoveProgress = ({double done, int titles, int total, Duration? left});

class LibraryFolder {
  LibraryFolder(this._settings, this._library, {required this.own, this.storage});
  final Settings _settings;
  final Library _library;

  /// Where the library goes unless the user chooses: the documents folder, or on Android Hon's
  /// own folder, which file apps can't open.
  final String own;

  /// Null where Hon can use any folder and doesn't ask about it.
  final SharedStorage? storage;

  String get path {
    final d = _settings.s('dl.dir').trim();
    return d.isEmpty ? own : d;
  }

  /// Folders the library was in, with titles still to bring.
  List<String> get rest => _settings.libraryRest;

  bool get mustAsk => storage != null && !_settings.folderAsked;

  void answered() => _settings.folderAsked = true;

  /// Whether the folder can be used: allowed, and its card in the phone.
  Future<bool> reachable() async {
    final s = storage;
    if (s == null || _isOwn(path)) return true;
    if (!await s.allowed()) return false;
    try {
      await Directory(path).create(recursive: true);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Whether the system lets Hon open what's in [path].
  Future<bool> mayOpen(String path) async => storage == null || _isOwn(path) || await storage!.allowed();

  /// Asks for that where it's missing. Whether it may now.
  Future<bool> askToOpen(String path) async => await mayOpen(path) || await storage!.allow();

  bool _isOwn(String x) => p.equals(x, own) || p.isWithin(p.dirname(own), x);

  /// [path] as file apps name it.
  String shown(String path) {
    if (storage == null) return path;
    if (_isOwn(path)) return tr('Inside the app');
    final parts = p.split(path);
    if (parts.length > 3 && p.isWithin('/storage/emulated', path)) return p.joinAll([tr('Internal storage'), ...parts.skip(4)]);
    if (parts.length > 2 && p.isWithin('/storage', path)) return p.joinAll([tr('SD card'), ...parts.skip(3)]);
    return path;
  }

  /// [path] within a sentence.
  String named(String path) => storage != null && _isOwn(path) ? tr("the app's own folder") : shown(path);

  /// Where the library goes when the user picks [picked]. A storage's root and the folders right
  /// under it that every app shares get a folder of its own inside: Hon would list their pictures
  /// as titles, and hide them from the gallery.
  @visibleForTesting
  static String inside(String picked, String name) {
    final parts = p.split(p.normalize(picked));
    final below = parts.length < 2 || parts[1] != 'storage' ? null : parts.skip(parts.length > 2 && parts[2] == 'emulated' ? 4 : 3).toList();
    final shared = below != null && (below.isEmpty || below.length == 1 && _everyones.contains(below.single.toLowerCase()));
    return shared ? p.join(picked, name) : picked;
  }

  static const _everyones = {
    'alarms', 'android', 'audiobooks', 'dcim', 'documents', 'download', 'movies', 'music', 'notifications', 'pictures', 'podcasts',
    'recordings', 'ringtones',
  };

  /// The folder the user picks, or null when they go back.
  Future<String?> pick() async {
    final picked = await storage!.pick();
    return picked == null ? null : inside(picked, p.basename(await storage!.home()));
  }

  /// The library is at [to] from now on. With [bring], what the old folder holds waits for
  /// [bringRest]. Throws a [FileSystemException], with nothing changed, when [to] can't be
  /// written to or the change can't be saved.
  Future<void> use(String to, {bool bring = false}) async {
    final from = path;
    await _tryWriting(to);
    if (!_same(from, to)) {
      await _library.writes.whole(() async {
        final before = (_settings.s('dl.dir'), rest);
        try {
          _settings.libraryAt(p.equals(to, own) ? null : to, [
            for (final r in {...rest, if (bring) from})
              if (!_same(r, to)) r,
          ]);
          // On the disk before any title moves: after a crash the old settings would look for
          // them where they no longer are.
          await _settings.save();
        } on FileSystemException {
          _settings.libraryAt(before.$1.isEmpty ? null : before.$1, before.$2);
          rethrow;
        }
        await _library.scan();
      });
    }
    answered();
  }

  static Future<void> _tryWriting(String dir) async {
    await Directory(dir).create(recursive: true);
    final f = File(p.join(dir, '.hon-test'));
    await f.writeAsBytes(const [1], flush: true);
    await f.delete();
  }

  /// Also by another path to it: /sdcard is a link.
  static bool _same(String a, String b) {
    if (p.equals(a, b)) return true;
    final x = Directory(a), y = Directory(b);
    return x.existsSync() && y.existsSync() && FileSystemEntity.identicalSync(x.resolveSymbolicLinksSync(), y.resolveSymbolicLinksSync());
  }

  /// Asks for access to the folders in [rest] where Hon lost it.
  Future<void> allowRest() async {
    final s = storage;
    if (s != null && !rest.every(_isOwn) && !await s.allowed()) await s.allow();
  }

  /// Without access a folder looks empty, as if everything had been brought.
  Future<void> _checkOpen(String from) async {
    if (!await mayOpen(from)) throw FolderClosed(named(from));
  }

  /// Brings what [rest] holds, telling [progress]. A title that fails doesn't keep
  /// the others back: [NotMoved] comes at the end. Returns whether the old files are gone too;
  /// a read-only card keeps them.
  Future<bool> bringRest(Stop stop, {void Function(MoveProgress)? progress}) =>
      _library.writes.whole(() => _bringRest(stop, progress));

  Future<bool> _bringRest(Stop stop, void Function(MoveProgress)? progress) async {
    await _library.writes.check?.call();
    var gone = true;
    NotMoved? failed;
    try {
      final to = path;
      for (final from in rest) {
        stop.check();
        await _checkOpen(from);
        // With its drive out there would be nothing to bring, and the folder would be forgotten. A
        // move that was cut off may have emptied it too: then each title's place in the new one is taken.
        final known = [for (final i in _library.items) if (p.isWithin(from, i.path)) p.join(to, p.relative(i.path, from: from))];
        if (known.isNotEmpty) {
          final how = await folderAway(from);
          if (how == FolderAway.drive || how != null && !await _allThere(known)) throw NotConnected(named(from));
        }
        final steps = await stop.step(_plan(from, to));
        final total = [for (final s in steps) ...s].fold(0, (n, b) => n + _weight(b));
        // A title is over with the last of its chapters.
        final chapters = <String, int>{};
        for (final u in steps.expand((s) => s).expand((b) => b)) {
          if (u.title case final t?) chapters.update(t, (n) => n + 1, ifAbsent: () => 1);
        }
        final titles = chapters.length, clock = Stopwatch()..start();
        var done = 0;
        for (final s in steps) {
          // A chapter that stays keeps its series' details beside it.
          if (failed != null && identical(s, steps.last)) break;
          final step = stop.child();
          Object? ended;
          await Future.wait([
            for (final b in s)
              _pool.run(() async {
                final (dates, problem) = await _bring(b, from);
                failed ??= problem;
                if (dates.isNotEmpty) await storage?.dateFolders(dates);
                done += _weight(b);
                for (final u in b) {
                  if (u.title case final t?) chapters.update(t, (n) => n - 1);
                }
                chapters.removeWhere((_, n) => n == 0);
                progress?.call((done: done / total, titles: titles - chapters.length, total: titles, left: moveLeft(clock.elapsed, done / total)));
              }, stop: step).catchError((Object e) {
                if (e is Stopped) return;
                ended ??= e;
                step.stop();
              }),
          ]);
          if (ended != null) throw ended!;
          stop.check();
        }
        if (failed != null) continue;
        await _checkOpen(from);
        gone = await _leave(from, to) && gone;
        _settings.libraryRest = [for (final r in rest) if (r != from) r];
      }
    } finally {
      await _library.scan();
    }
    if (failed case final f?) throw f;
    return gone;
  }

  // Each file waits for the storage to have it; several wait together.
  static final _pool = Pool(6);

  // A small file costs about as much as these bytes.
  static int _weight(List<MoveUnit> batch) => batch.fold(0, (n, u) => n + u.size + u.files.length * (256 << 10));

  // Static, so what goes to the isolate can't hold on to this.
  static Future<bool> _allThere(List<String> paths) =>
      Isolate.run(() => paths.every((x) => FileSystemEntity.typeSync(x) != FileSystemEntityType.notFound));
  static Future<List<List<List<MoveUnit>>>> _plan(String from, String to) => Isolate.run(() => _steps(planMove(from, to)));
  static Future<(Map<String, DateTime>, NotMoved?)> _bring(List<MoveUnit> b, String from) => Isolate.run(() => _bringAll(b, from));
  static Future<bool> _leave(String from, String to) => Isolate.run(() => _leaveFolder(from, to));
}

/// What a move that took [spent] for [done] of its work still needs; null while it's too early
/// to tell, and at the end.
@visibleForTesting
Duration? moveLeft(Duration spent, double done) =>
    spent < const Duration(seconds: 3) || done < .02 || done >= 1 ? null : spent * ((1 - done) / done);

enum MoveKind {
  /// A folder of pages.
  pages,

  /// An archive, with the files older versions kept beside it.
  archive,

  /// A series' details and cover. [seriesFirst] puts a copy in the new folder before the
  /// chapters, and [series] takes the old ones away after them, so both halves of a series
  /// that was stopped halfway are read as one.
  seriesFirst,
  series,
}

/// What moves whole or not at all: never half a title on either side.
class MoveUnit {
  final MoveKind kind;

  /// The folder of pages or of the series, or the archive.
  final String from, to;

  /// Names in the folder; for an archive, what its name is followed by.
  final List<String> files;
  final int size;

  /// The old folder's date, which titles in folders are sorted by.
  final DateTime date;

  /// The old folder of the series it's a chapter of, or its own; null for a series' details.
  final String? title;
  const MoveUnit(this.kind, this.from, this.to, this.files, this.size, this.date, {this.title});
}

/// Batches that can go side by side, one step after another: every series' details, so chapters
/// come to a series; folders with titles inside them, or those would take their place; what has
/// a free place to itself; what may need another name, one at a time, so no two take the same;
/// and the old details last.
List<List<List<MoveUnit>>> _steps(List<MoveUnit> units) {
  bool about(MoveUnit u) => u.kind == MoveKind.seriesFirst || u.kind == MoveKind.series;
  final places = <String>{}, holders = <String>{};
  for (final u in units) {
    for (var d = p.dirname(u.from); holders.add(d);) {
      d = p.dirname(d);
    }
  }
  bool holds(MoveUnit u) => u.kind == MoveKind.pages && holders.contains(u.from);
  final titles = [
    for (final u in units)
      if (!about(u) && !holds(u)) (u, !places.add(u.to.toLowerCase()) || FileSystemEntity.typeSync(u.to) != FileSystemEntityType.notFound),
  ];
  return [
    _batches([for (final u in units) if (u.kind == MoveKind.seriesFirst) u]),
    for (final b in _batches([for (final u in units) if (holds(u)) u])) [b],
    _batches([for (final (u, taken) in titles) if (!taken) u]),
    for (final b in _batches([for (final (u, taken) in titles) if (taken) u])) [b],
    _batches([for (final u in units) if (u.kind == MoveKind.series) u]),
  ];
}

/// Few enough at a time that a stop or the progress never waits long.
List<List<MoveUnit>> _batches(List<MoveUnit> units) {
  final out = <List<MoveUnit>>[];
  var size = 0, files = 0;
  for (final u in units) {
    if (out.isEmpty || size >= 32 << 20 || files >= 50) {
      out.add([]);
      size = files = 0;
    }
    out.last.add(u);
    size += u.size;
    files += u.files.length;
  }
  return out;
}

/// What the library in [from] is made of, with its place under [to]. Other files stay.
List<MoveUnit> planMove(String from, String to) {
  final root = Directory(from);
  if (!root.existsSync()) {
    // Deleted, with nothing left to bring; or its card is out.
    if (root.parent.existsSync()) return const [];
    throw FolderGone(from);
  }
  final out = <MoveUnit>[];
  void visit(Directory d, String there, int depth, String? series) {
    final entries = d.listSync(followLinks: false), when = d.statSync().modified;
    final names = {for (final e in entries) if (e is File) p.basename(e.path)};
    int size(Iterable<String> of) => of.fold(0, (n, x) => n + File(p.join(d.path, x)).lengthSync());
    var place = there;
    List<String>? about;
    if (depth > 0) {
      place = _placeFor(d.path, there);
      final unfinished = names.contains('.incomplete');
      final own = [for (final n in names) if (isImage(n) || _details.contains(n.toLowerCase()) || (unfinished && n.endsWith('.part'))) n];
      if (unfinished || own.any((n) => isImage(n) && !isSeriesArt(n))) {
        out.add(MoveUnit(MoveKind.pages, d.path, there, own, size(own), when, title: series ?? d.path));
      } else if (own.isNotEmpty) {
        // What tells the series apart comes first.
        about = own..sort((a, b) => a == 'info.json' ? -1 : b == 'info.json' ? 1 : 0);
        out.add(MoveUnit(MoveKind.seriesFirst, d.path, place, own, size(own), when));
      }
    }
    for (final n in names) {
      if (!_archives.contains(p.extension(n).toLowerCase())) continue;
      final parts = [for (final end in const ['', '.json', '.cover']) if (names.contains('$n$end')) end];
      out.add(MoveUnit(MoveKind.archive, p.join(d.path, n), p.join(place, n), parts, size([for (final x in parts) '$n$x']), when,
          title: about != null ? d.path : series ?? p.join(d.path, n)));
    }
    for (final e in entries) {
      if (e is Directory && !p.equals(e.path, to)) visit(e, p.join(place, p.basename(e.path)), depth + 1, about != null ? d.path : series);
    }
    if (about != null) out.add(MoveUnit(MoveKind.series, d.path, place, about, 0, when));
  }

  visit(root, to, 0, null);
  return out;
}

const _archives = {'.cbz', '.zip'}, _details = {'info.json', 'comicinfo.xml', '.incomplete'};

Iterable<String> _names(String to) sync* {
  yield to;
  final ext = _archives.contains(p.extension(to).toLowerCase()) ? p.extension(to) : '';
  for (var i = 2;; i++) {
    yield '${to.substring(0, to.length - ext.length)} ($i)$ext';
  }
}

/// Where the folder [from] goes: [to], or its next name that isn't taken. It's taken when the
/// library's scan wouldn't show there what it shows now (in another series, or under a download
/// still going on), or when a folder beside [from] has that name. A series only shares a folder
/// with itself, which is also where a move that was cut off goes on.
String _placeFor(String from, String to) {
  String? series(String dir) {
    try {
      final g = Gallery.decode(readText(File(p.join(dir, 'info.json'))));
      return g != null && g.isSeries ? g.key : null;
    } on FileSystemException {
      return null;
    }
  }

  final mine = series(from);
  final beside = {for (final e in Directory(p.dirname(from)).listSync(followLinks: false)) p.basename(e.path).toLowerCase()};
  bool promised(String x) => x != to && beside.contains(p.basename(x).toLowerCase());
  bool free(String x) {
    final type = FileSystemEntity.typeSync(x);
    if (type == FileSystemEntityType.notFound) return true;
    if (type != FileSystemEntityType.directory) return false;
    final names = [for (final e in Directory(x).listSync(followLinks: false)) p.basename(e.path)];
    return mine == null ? !names.contains('.incomplete') && series(x) == null : names.every((n) => n.endsWith('.part'));
  }

  if (mine != null) {
    final begun = _names(to)
        .takeWhile((x) => promised(x) || FileSystemEntity.typeSync(x) != FileSystemEntityType.notFound)
        .where((x) => series(x) == mine)
        .firstOrNull;
    if (begun != null) return begun;
  }
  return _names(to).firstWhere((x) => !promised(x) && free(x));
}

/// The new folders with the dates they should have, and the first that failed. A full disk ends
/// it: every other one would fail too.
Future<(Map<String, DateTime>, NotMoved?)> _bringAll(List<MoveUnit> units, String root) async {
  final dates = <String, DateTime>{};
  NotMoved? failed;
  for (final u in units) {
    final String at;
    try {
      at = await bringUnit(u);
    } on Exception catch (e) {
      if (e is FileSystemException && const {28, 112}.contains(e.osError?.errorCode)) rethrow;
      failed ??= NotMoved(u.from, e);
      continue;
    }
    if (at != u.from && u.kind == MoveKind.pages) dates[at] = u.date;
    var d = Directory(u.kind == MoveKind.archive ? p.dirname(u.from) : u.from);
    while (p.isWithin(root, d.path) && _removeEmpty(d)) {
      d = d.parent;
    }
  }
  return (dates, failed);
}

/// Whether [d] is gone.
bool _removeEmpty(Directory d) {
  try {
    if (d.existsSync()) d.deleteSync();
    return true;
  } on FileSystemException {
    return false;
  }
}

/// An original whose copy is checked. Where it can't be deleted, it only takes up space.
void _remove(File f) {
  try {
    f.deleteSync();
  } on FileSystemException {
    // Counted by [_leaveFolder].
  }
}

/// Brings [u] and returns where it is now. The original goes only once the new one is on the
/// disk and reads the same. Another title by its name keeps it, and [u] gets the next free one.
/// Without [rename] it's copied, as it is to another storage.
@visibleForTesting
Future<String> bringUnit(MoveUnit u, {bool rename = true}) async {
  if (FileSystemEntity.typeSync(u.to) != FileSystemEntityType.notFound && FileSystemEntity.identicalSync(u.from, u.to)) return u.from;
  return switch (u.kind) {
    MoveKind.pages => await _bringPages(u, rename),
    MoveKind.archive => _bringArchive(u, rename),
    MoveKind.seriesFirst || MoveKind.series => _bringSeries(u),
  };
}

Future<String> _bringPages(MoveUnit u, bool rename) async {
  final from = Directory(u.from), mark = 'moved from ${u.from}';
  if (!from.existsSync()) return u.to;
  for (final to in _names(u.to)) {
    if (FileSystemEntity.isFileSync(to)) continue;
    final dir = Directory(to), marker = File(p.join(to, '.incomplete'));
    final mine = marker.existsSync() && readText(marker) == mark;
    if (!mine && dir.existsSync()) {
      // A download still going on hides its folder, whatever is in it.
      if (marker.existsSync() && !u.files.contains('.incomplete')) continue;
      if (!u.files.every((n) => _sameBytes(File(p.join(u.from, n)), File(p.join(to, n))))) continue;
    } else {
      if (rename && !mine && from.listSync().length == u.files.length) {
        dir.parent.createSync(recursive: true);
        try {
          from.renameSync(to);
          return to;
        } on FileSystemException {
          // On another storage: copied instead.
          if (dir.existsSync()) continue;
        }
      }
      // The scan passes over a folder with this mark, so half a title never shows.
      dir.createSync(recursive: true);
      await marker.writeAsString(mark, flush: true);
      for (final n in u.files) {
        // Under its own name at once: the mark hides it until it's whole, and on shared storage
        // Android's media index makes each rename cost more than the copy.
        if (n != '.incomplete') _copy(p.join(u.from, n), p.join(to, n), hidden: true);
      }
      if (u.files.contains('.incomplete')) {
        _copy(p.join(u.from, '.incomplete'), marker.path);
      } else {
        marker.deleteSync();
      }
    }
    // Its own mark last: without it what's left would show as a title.
    for (final n in [...u.files.where((n) => n != '.incomplete'), if (u.files.contains('.incomplete')) '.incomplete']) {
      _remove(File(p.join(u.from, n)));
    }
    _removeEmpty(from);
    return to;
  }
  throw StateError('unreachable');
}

String _bringArchive(MoveUnit u, bool rename) {
  final from = File(u.from);
  if (!from.existsSync()) return u.to;
  for (final to in _names(u.to)) {
    if (FileSystemEntity.typeSync(to) == FileSystemEntityType.notFound) {
      Directory(p.dirname(to)).createSync(recursive: true);
      for (final end in u.files.reversed) {
        final a = '${u.from}$end', b = '$to$end';
        if (rename) {
          try {
            File(a).renameSync(b);
            continue;
          } on FileSystemException {
            // On another storage: copied instead.
          }
        }
        _copy(a, b);
        _remove(File(a));
      }
      return to;
    }
    if (!_sameBytes(from, File(to))) continue;
    for (final end in u.files) {
      if (!File('$to$end').existsSync()) _copy('${u.from}$end', '$to$end');
      if (end.isEmpty || _sameBytes(File('${u.from}$end'), File('$to$end'))) _remove(File('${u.from}$end'));
    }
    return to;
  }
  throw StateError('unreachable');
}

/// The new folder's own details win: they are the same series'.
String _bringSeries(MoveUnit u) {
  for (final n in u.files) {
    final a = File(p.join(u.from, n)), b = File(p.join(u.to, n));
    if (!a.existsSync()) continue;
    if (!b.existsSync()) _copy(a.path, b.path);
    if (u.kind == MoveKind.series && _sameBytes(a, b)) _remove(a);
  }
  return u.to;
}

/// On the disk and checked before it gets its name, with the original's date. [hidden]: it's
/// written under that name, in a folder nothing reads yet.
void _copy(String from, String to, {bool hidden = false}) {
  final file = File(from), part = File(hidden ? to : '$to.part');
  if (hidden && part.existsSync() && _sameBytes(file, part)) return;
  part.parent.createSync(recursive: true);
  try {
    file.copySync(part.path);
    final f = part.openSync(mode: FileMode.append);
    try {
      f.flushSync();
    } finally {
      f.closeSync();
    }
    if (!_sameBytes(file, part)) throw BadCopy(from);
    try {
      part.setLastModifiedSync(file.lastModifiedSync());
    } on FileSystemException {
      // Some cards refuse dates: it's listed as new.
    }
    if (!hidden) part.renameSync(to);
  } on Object {
    if (part.existsSync()) part.deleteSync();
    rethrow;
  }
}

bool _sameBytes(File a, File b) {
  if (b.statSync().type != FileSystemEntityType.file || a.lengthSync() != b.lengthSync()) return false;
  final x = a.openSync(), y = b.openSync();
  try {
    while (true) {
      final i = x.readSync(1 << 20), j = y.readSync(1 << 20);
      if (!listEquals(i, j)) return false;
      if (i.isEmpty) return true;
    }
  } finally {
    x.closeSync();
    y.closeSync();
  }
}

/// A folder with nothing more to bring: Hon's `.nomedia` goes, and the folder itself once empty.
/// False when titles stayed in it though their copies are made.
bool _leaveFolder(String from, String to) {
  final root = Directory(from), mark = File(p.join(from, '.nomedia'));
  if (!root.existsSync()) return true;
  if (planMove(from, to).any((u) => u.kind == MoveKind.pages || u.kind == MoveKind.archive)) return false;
  if (mark.existsSync() && mark.lengthSync() == 0) _remove(mark);
  _removeEmpty(root);
  return true;
}
