import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart' hide ZLibDecoder;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'library_writes.dart';
import 'models.dart';
import 'naming.dart';
import 'change.dart';
import 'l10n.dart';
import 'telemetry.dart';

const imageExts = {'.jpg', '.jpeg', '.png', '.gif', '.webp', '.avif', '.bmp'};
bool isImage(String path) => imageExts.contains(p.extension(path).toLowerCase());

const archiveExts = {'.cbz', '.zip'};
bool isArchiveFile(String path) => archiveExts.contains(p.extension(path).toLowerCase());

/// Android's media scanner skips folders with a `.nomedia` file, and everything under them.
Future<void> markNoMedia(String root, bool on) async {
  final f = File(p.join(root, '.nomedia'));
  try {
    if (on) {
      if (!await f.exists()) await (await f.create(recursive: true)).writeAsBytes(const []);
    } else if (await f.exists()) {
      await f.delete();
    }
  } on FileSystemException {
    // Can't write there, so gallery apps may list it.
  }
}

bool isSeriesArt(String path) => isImage(path) && p.basenameWithoutExtension(path).toLowerCase() == 'cover';

class LibraryItem {
  final Gallery gallery;
  final String path; // folder or .cbz/.zip
  final DateTime added;
  final ZipPage? first; // an archive's page 1, found while scanning
  final File? art; // a series' own cover, saved in its folder


  /// A series' saved chapters in reading order; empty otherwise.
  final List<LibraryItem> chapters;

  /// What the files looked like when read, so a scan can tell they're the same; empty for
  /// items that are always read again.
  final String stamp;

  /// From a scan: the same as the item already known at [path].
  final bool unchanged;
  LibraryItem(this.gallery, this.path, this.added, {this.first, this.art, this.chapters = const [], this.stamp = ''})
      : unchanged = false {
    for (final c in chapters) {
      c.gallery.shareWith(gallery);
    }
  }
  LibraryItem.unchanged(this.path, this.added, this.stamp)
      : gallery = Gallery(source: '', id: '', title: ''),
        first = null,
        art = null,
        chapters = const [],
        unchanged = true;
  bool get isArchive => FileSystemEntity.isFileSync(path);
  bool get isSeries => gallery.isSeries;
  bool get managed => gallery.source != 'local';
}

/// A page read in place: a file in a folder or an entry in a CBZ. Nothing is unpacked or copied.
sealed class LocalPage {
  const LocalPage();
  Future<Uint8List> read();
}

final class FilePage extends LocalPage {
  final File file;
  const FilePage(this.file);
  @override
  Future<Uint8List> read() => file.readAsBytes();
}

/// Located from the central directory.
@immutable
final class ZipPage extends LocalPage {
  final String archive, name;
  final int header, packed, size, method, flags;
  final int modified; // the archive's, so a replaced file isn't served from memory
  const ZipPage(this.archive, this.name,
      {required this.header, required this.packed, required this.size, required this.method, required this.flags, required this.modified});

  @override
  Future<Uint8List> read() {
    final page = this;
    return Isolate.run(() => readZipPage(page));
  }

  @override
  bool operator ==(Object other) =>
      other is ZipPage && other.archive == archive && other.header == header && other.modified == modified;
  @override
  int get hashCode => Object.hash(archive, header, modified);
  @override
  String toString() => '$archive#$name';
}

/// The library is the folder on disk. Anything readable dropped in (image folders, CBZ, ZIP)
/// shows up; there's no database. Its parts are series keys (see [partsOf]) and [scanningPart].
class Library extends ChangeNotifier with Store {
  final String Function() root;

  /// Other folders whose titles show too: the library's old ones, while titles are still being
  /// brought from them (lib/core/library_folder.dart).
  final List<String> Function() rest;
  Library(this.root, {this.rest = _none, LibraryWrites? writes}) : writes = writes ?? LibraryWrites();

  /// How anything is written in [root].
  final LibraryWrites writes;
  static List<String> _none() => const [];

  List<String> get _roots {
    final all = [root(), ...rest()];
    return [for (final x in all) if (!all.any((y) => p.isWithin(y, x))) x];
  }

  List<LibraryItem> items = [];
  Map<String, LibraryItem> byKey = {};

  /// The saved series that holds the chapter [key], if any. Indexed once per change: it's asked
  /// for every card and every selected title.
  LibraryItem? seriesHolding(String key) {
    final at = (items, items.length, generation);
    if (_holdingAt != at) {
      _holdingAt = at;
      _holding = {
        for (final s in items)
          if (s.isSeries)
            for (final c in s.chapters) c.gallery.key: s,
      };
    }
    return _holding[key];
  }

  Object? _holdingAt;
  var _holding = <String, LibraryItem>{};
  /// Apart from the items: a scan starting or ending changes nothing worked out from them.
  bool get scanning => _scanning;
  bool _scanning = false;
  Part get scanningPart => part(_scanningPart);
  static const _scanningPart = 'scanning';

  set _scan(bool on) {
    if (on == _scanning) return;
    _scanning = on;
    changed(const [_scanningPart], quiet: true);
  }

  /// The parts [it] changes: its series, and each chapter's (a chapter saved from another
  /// series' page is looked up by its own).
  static Iterable<String> partsOf(LibraryItem it) => {it.gallery.seriesKey, for (final c in it.chapters) c.gallery.seriesKey};

  Future<void>? _running;

  /// What the next pass reads: those paths, or everything when null.
  Set<String>? _next = {};

  /// The whole library, or with [only] just those paths (a finished download's folder or
  /// archive), keeping the rest as it was. Calls are coalesced: one during a scan adds to the next
  /// pass, and each caller's future completes once its files were seen.
  Future<void> scan({Iterable<String>? only}) {
    final r = root();
    if (only == null || only.any((x) => !p.isWithin(r, x))) {
      _next = null;
    } else if (only.isEmpty) {
      return _running ?? Future.value();
    } else {
      _next?.addAll(only);
    }
    return _running ??= _passes();
  }

  bool _read = false;

  /// Completes once [items] is what the folder holds: after the first whole scan, and any running.
  Future<void> known() => _read ? _running ?? Future.value() : scan();

  Future<void> _passes() async {
    try {
      while (_next == null || _next!.isNotEmpty) {
        final parts = _next;
        _next = {};
        await Telemetry.span('scan', () => _scanOnce(parts));
      }
    } finally {
      _running = null;
    }
  }

  Future<void> _scanOnce(Set<String>? parts) async {
    _scan = true;
    final roots = _roots, only = parts?.toList();
    final old = <String, LibraryItem>{
      for (final i in items) ...{
        for (final c in i.chapters) c.path: c,
        i.path: i,
      },
    };
    final known = {for (final MapEntry(:key, :value) in old.entries) if (value.stamp.isNotEmpty) key: value.stamp};
    List<LibraryItem> found;
    try {
      found = await _scanAway(roots, known, only);
    } catch (e) {
      // A scan that broke says nothing about the files: what was found last time stays.
      debugPrint('Library scan failed: $e');
      _scan = false;
      return;
    }
    // What didn't change stays the same object, so work cached per item (unread counts, covers)
    // survives a scan after every download.
    LibraryItem keep(LibraryItem it) {
      if (it.unchanged) return old[it.path]!;
      if (!it.isSeries) return it;
      // All new, so none can be kept, and they came sorted.
      if (!it.chapters.any((c) => c.unchanged)) return it;
      final chapters = [for (final c in it.chapters) keep(c)];
      sortChapters(chapters, it.gallery);
      var added = it.added;
      for (final c in chapters) {
        if (c.added.isAfter(added)) added = c.added;
      }
      if (old[it.path] case final was? when was.stamp == it.stamp && was.added == added && listEquals(was.chapters, chapters)) {
        return was;
      }
      return LibraryItem(it.gallery, it.path, added, art: it.art, chapters: chapters, stamp: it.stamp);
    }

    if (only == null) _read = true;
    final read = only == null ? null : {for (final x in only) p.normalize(x)};
    final merged = Telemetry.time('scan.merge', () => [
          for (final i in found) keep(i),
          if (only != null)
            for (final i in items)
              if (!_under(read!, i.path)) i,
        ]..sort((a, b) => b.added.compareTo(a.added)), () => {'items': found.length});
    _scan = false;
    // Nothing new: what's worked out from the items stays.
    if (listEquals(merged, items)) return;
    final before = {for (final i in items) i.path: i}, now = {for (final i in merged) i.path};
    final moved = {
      for (final i in merged)
        if (!identical(before[i.path], i)) ...{...partsOf(i), if (before[i.path] case final was?) ...partsOf(was)},
      for (final i in items)
        if (!now.contains(i.path)) ...partsOf(i),
    };
    items = merged;
    byKey = {
      for (final i in merged) ...{
        for (final c in i.chapters) c.gallery.key: c,
        i.gallery.key: i,
      },
    };
    Telemetry.time('scan.notify', () => changed(moved), () => {'items': merged.length, 'parts': moved.length});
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

  /// In reading order, read in place.
  Future<List<LocalPage>> pages(LibraryItem it) async {
    if (it.isSeries) return const [];
    if (it.isArchive) return _inIsolate(archivePages, it.path);
    final files = [
      await for (final e in Directory(it.path).list()) if (e is File && isImage(e.path)) e
    ]..sort((a, b) => naturalCompare(p.basename(a.path), p.basename(b.path)));
    return [for (final f in files) FilePage(f)];
  }

  /// An archive's page 1 was found while scanning, so nothing is opened again. A series uses its
  /// own cover, else its first chapter's.
  /// The cover [cover] last found for each item, so a card built again (after a swipe
  /// between categories) draws it at once instead of blank for a frame.
  final _lastCover = <String, LocalPage?>{};
  LocalPage? lastCover(LibraryItem it) => _lastCover[it.path];

  Future<LocalPage?> cover(LibraryItem it) async => _lastCover[it.path] = await _cover(it);

  Future<LocalPage?> _cover(LibraryItem it) async {
    if (it.art case final art?) return FilePage(art);
    if (it.isSeries) return it.chapters.isEmpty ? null : cover(it.chapters.first);
    if (!it.isArchive) return (await pages(it)).firstOrNull;
    final old = File('${it.path}.cover');
    if (await old.exists()) return FilePage(old);
    return it.first;
  }

  /// Whether [folder] has a cover of its own.
  Future<bool> hasArt(String folder) async {
    try {
      return await Directory(folder).list(followLinks: false).any((e) => e is File && isSeriesArt(e.path));
    } on FileSystemException {
      return false;
    }
  }

  /// Unless it already has one. Returns whether it wrote it. Within the write [w]; without one it's a write of its own.
  Future<bool> saveArt(String folder, List<int> bytes, String url, {TitleWrite? w}) async {
    if (w == null) return writes.title((w) => saveArt(folder, bytes, url, w: w));
    final ext = imageExt(bytes, url);
    if (ext.isEmpty || !await Directory(folder).exists() || await hasArt(folder)) return false;
    final tmp = File(p.join(folder, 'cover.part'));
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(p.join(folder, 'cover.$ext'));
    return true;
  }

  Future<void> delete(LibraryItem it) => writes.title((_) async {
        // It may have moved, or its series got chapters, while this waited its turn.
        final now = _at(it.path) ?? byKey[it.gallery.key];
        if (now != null) await _delete(now);
      }, series: it.gallery.seriesKey);

  LibraryItem? _at(String path) {
    for (final i in items) {
      if (i.path == path) return i;
      for (final c in i.chapters) {
        if (c.path == path) return c;
      }
    }
    return null;
  }

  Future<void> _delete(LibraryItem it) async {
    final parent = items.where((s) => s.chapters.contains(it)).firstOrNull;
    // Deleting the last chapter deletes the series.
    if (parent != null && parent.chapters.length == 1) return _delete(parent);
    await _deleteFiles(it);
    // A new series item, not the old one changed: work cached per item must see the difference.
    if (parent != null) {
      final left = [for (final c in parent.chapters) if (c != it) c];
      final added = left.map((c) => c.added).reduce((a, b) => a.isAfter(b) ? a : b);
      final now = LibraryItem(parent.gallery, parent.path, added, art: parent.art, chapters: left, stamp: parent.stamp);
      items[items.indexOf(parent)] = now;
      byKey[parent.gallery.key] = now;
    }
    items.remove(it);
    byKey.remove(it.gallery.key);
    for (final c in it.chapters) {
      byKey.remove(c.gallery.key);
    }
    changed({...partsOf(it), if (parent != null) ...partsOf(parent)});
  }

  Future<void> _deleteFiles(LibraryItem it) async {
    if (it.isSeries) {
      for (final c in it.chapters) {
        await _deleteFiles(c);
      }
      final info = File(p.join(it.path, 'info.json'));
      if (await info.exists()) await info.delete();
      if (it.art case final art? when await art.exists()) await art.delete();
      if (await Directory(it.path).list().isEmpty) await Directory(it.path).delete();
    } else if (it.isArchive) {
      for (final f in [it.path, '${it.path}.json', '${it.path}.cover']) {
        if (await File(f).exists()) await File(f).delete();
      }
    } else {
      // Only pages and our metadata, so unrelated files or galleries nested in the folder survive.
      await for (final e in Directory(it.path).list(followLinks: false)) {
        if (e is File && (isImage(e.path) || p.basename(e.path) == 'info.json')) {
          await e.delete();
        }
      }
      if (await Directory(it.path).list().isEmpty) await Directory(it.path).delete();
    }
  }

  /// Older versions unpacked opened archives into the cache; pages are read from the archive now.
  static Future<void> dropOldCaches(String cacheDir) async {
    for (final d in ['unpacked', 'covers']) {
      try {
        await Directory(p.join(cacheDir, d)).delete(recursive: true);
      } on FileSystemException {
        // Missing or busy; nothing reads it any more.
      }
    }
  }
}

/// The library under [root], found on an isolate with plain file calls (tens of thousands of
/// small async ones on the UI isolate are slow). Items whose [known] stamp is
/// unchanged come back as [LibraryItem.unchanged] stubs and aren't read again; a series always
/// comes back whole, its chapters unsorted.
List<LibraryItem> scanTree(String root, Map<String, String> known, {List<String>? only}) {
  final out = <LibraryItem>[], scan = _Scan(root, known);
  if (only == null) {
    final dir = Directory(root);
    if (dir.existsSync()) scan.dir(dir, out, 0);
  }
  for (final path in only ?? const <String>[]) {
    // As the whole scan would find it on its way down from the root.
    final depth = p.split(p.relative(path, from: root)).length;
    if (FileSystemEntity.isDirectorySync(path)) {
      scan.dir(Directory(path), out, depth);
    } else if (FileSystemEntity.isFileSync(path) && isArchiveFile(path)) {
      out.add(scan._archive(File(path)));
    }
  }
  return out;
}

class _Scan {
  final String root;
  final Map<String, String> known;
  _Scan(this.root, this.known);

  List<FileSystemEntity> _list(Directory d) {
    try {
      return d.listSync(followLinks: false);
    } on FileSystemException {
      return const [];
    }
  }

  /// Null when it can't be read or isn't one: the item is then listed by its name.
  Gallery? _read(File info) {
    try {
      return Gallery.decode(info.readAsStringSync());
    } on FileSystemException {
      return null;
    }
  }

  String _stampOf(FileStat s) => s.type == FileSystemEntityType.notFound ? '-' : '${s.modified.microsecondsSinceEpoch}:${s.size}';

  void dir(Directory d, List<LibraryItem> out, int depth) {
    final entries = _list(d);
    if (entries.any((e) => p.basename(e.path) == '.incomplete')) return;
    final series = depth > 0 ? _seriesInfo(entries) : null;
    if (series != null) {
      final it = _series(d, series.$1, series.$2, entries);
      if (it.chapters.isNotEmpty) out.add(it);
      return;
    }
    var images = 0;
    for (final e in entries) {
      if (e is Directory && depth < 8) {
        dir(e, out, depth + 1);
      } else if (e is File) {
        if (isImage(e.path)) images++;
        if (isArchiveFile(e.path)) out.add(_archive(e));
      }
    }
    if (images > 0 && depth > 0) out.add(_folder(d, images));
  }

  (Gallery, String)? _seriesInfo(List<FileSystemEntity> entries) {
    final info = entries.whereType<File>().where((e) => p.basename(e.path) == 'info.json').firstOrNull;
    if (info == null || entries.any((e) => e is File && isImage(e.path) && !isSeriesArt(e.path))) return null;
    final stamp = _stampOf(info.statSync());
    final g = _read(info);
    return g != null && g.isSeries ? (g, stamp) : null;
  }

  /// Each image folder or archive inside is a chapter.
  LibraryItem _series(Directory d, Gallery g, String infoStamp, List<FileSystemEntity> entries) {
    final chapters = <LibraryItem>[];
    for (final e in entries) {
      if (e is Directory) {
        // Chapters are one level down. Anything deeper is ignored, as are chapters still downloading.
        if (_chapter(e) case final c?) chapters.add(c);
      } else if (e is File && isArchiveFile(e.path)) {
        chapters.add(_archive(e));
      }
    }
    // Dated by its chapters, so saving the cover later doesn't make it look newly added.
    var added = chapters.isEmpty ? d.statSync().modified : chapters.first.added;
    for (final c in chapters) {
      if (c.added.isAfter(added)) added = c.added;
    }
    // Here rather than on the UI isolate, unless some chapters are only stubs: those have no details
    // to sort by yet.
    if (!chapters.any((c) => c.unchanged)) sortChapters(chapters, g);
    final art = entries.whereType<File>().where((e) => isSeriesArt(e.path)).firstOrNull;
    return LibraryItem(g, d.path, added, art: art, chapters: chapters, stamp: '$infoStamp ${art?.path}');
  }

  /// Listed again only when the folder or its info.json changed (a page or the .incomplete
  /// mark coming or going changes the folder).
  LibraryItem? _chapter(Directory e) {
    final ds = e.statSync(), info = File(p.join(e.path, 'info.json'));
    final stamp = '${_stampOf(ds)} ${_stampOf(info.statSync())}';
    if (known[e.path] == stamp) return LibraryItem.unchanged(e.path, ds.modified, stamp);
    final inside = _list(e);
    if (inside.any((x) => p.basename(x.path) == '.incomplete')) return null;
    final images = inside.where((x) => x is File && isImage(x.path)).length;
    return images > 0 ? _item(e.path, info, p.basename(e.path), images, ds.modified, stamp) : null;
  }

  LibraryItem _folder(Directory d, int images) {
    final info = File(p.join(d.path, 'info.json'));
    return _item(d.path, info, p.basename(d.path), images, d.statSync().modified, '');
  }

  LibraryItem _item(String path, File info, String name, int pages, DateTime modified, String stamp, {ZipPage? first}) {
    final g = _read(info) ?? Gallery(source: 'local', id: p.relative(path, from: root), title: name, pages: pages);
    // It holds pages, whatever its info.json says.
    if (g.isSeries) g.kind = 'gallery';
    return LibraryItem(g, path, modified, first: first, stamp: stamp);
  }

  // Opened only when the archive changed.
  LibraryItem _archive(File f) {
    final src = f.path, stat = f.statSync(), stamp = _stampOf(stat);
    if (known[src] == stamp) return LibraryItem.unchanged(src, stat.modified, stamp);
    ArchiveSummary? sum;
    try {
      sum = archiveSummary(src);
    } on Object {
      sum = null; // unreadable: still listed, by name
    }
    final g = switch (sum?.info) { final inside? => Gallery.decode(inside), null => null };
    if (g != null) {
      _tidy(src, g, sum!.first);
      if (g.isSeries) g.kind = 'gallery';
      return LibraryItem(g, src, stat.modified, first: sum.first, stamp: stamp);
    }
    // Older downloads kept the details beside the archive.
    return _item(src, File('$src.json'), p.basenameWithoutExtension(src), 0, stat.modified, stamp, first: sum?.first);
  }

  /// Older versions wrote name.cbz.json and name.cbz.cover beside each CBZ. Only removed when
  /// they match the archive exactly.
  void _tidy(String src, Gallery inside, ZipPage? first) {
    try {
      final json = File('$src.json');
      if (json.existsSync()) {
        if (_read(json)?.key == inside.key) json.deleteSync();
      }
      final cover = File('$src.cover');
      if (first != null && cover.existsSync() && cover.lengthSync() == first.size) {
        if (listEquals(readZipPage(first), cover.readAsBytesSync())) cover.deleteSync();
      }
    } on Object {
      // Leave anything that can't be checked.
    }
  }
}

/// The chapters [series] lists, by number when all have one, else in its order; then the ones
/// it doesn't list (added by hand), by name.
void sortChapters(List<LibraryItem> chapters, Gallery series) {
  final order = {for (final (i, c) in series.chapters.indexed) c.id: i};
  bool listed(LibraryItem c) => order.containsKey(c.gallery.chapter);
  final numbered = chapters.where(listed).every((c) => c.gallery.chapterNumber != null);
  chapters.sort((a, b) {
    if (listed(a) != listed(b)) return listed(a) ? -1 : 1;
    if (!listed(a)) return naturalCompare(p.basename(a.path), p.basename(b.path));
    final n = numbered ? a.gallery.chapterNumber!.compareTo(b.gallery.chapterNumber!) : 0;
    return n != 0 ? n : order[a.gallery.chapter]!.compareTo(order[b.gallery.chapter]!);
  });
}

// Top level, so the closures sent to the isolate can't capture the Library.
Future<List<LibraryItem>> _scanAway(List<String> roots, Map<String, String> known, List<String>? only) => Isolate.run(() => [
      for (final r in roots) ...scanTree(r, known, only: only == null ? null : [for (final x in only) if (p.isWithin(r, x)) x]),
    ]);

Future<T> _inIsolate<T>(T Function(String) f, String arg) => Isolate.run(() => f(arg));

typedef ArchiveSummary = ({String? info, ZipPage? first});

ArchiveSummary archiveSummary(String src) {
  final (pages, texts, _) = _index(src, texts: const {'info.json'});
  return (info: texts['info.json'], first: pages.firstOrNull);
}

/// Reading order, from the central directory.
List<ZipPage> archivePages(String src) => _index(src).$1;

/// Its pages, how many [files] it lists (none when it's no archive), and what its `info.json` and
/// `ComicInfo.xml` (whatever its case) say.
({List<ZipPage> pages, int files, String? info, String? comicInfo}) archiveContents(String src) {
  final (pages, texts, files) = _index(src, texts: const {'info.json', 'comicinfo.xml'});
  return (pages: pages, files: files, info: texts['info.json'], comicInfo: texts['comicinfo.xml']);
}

/// [texts]: files at the archive's top to read too, by their name in lower case.
(List<ZipPage>, Map<String, String>, int) _index(String src, {Set<String> texts = const {}}) {
  final modified = File(src).lastModifiedSync().millisecondsSinceEpoch;
  final input = InputFileStream(src);
  final pages = <ZipPage>[];
  final found = <String, ZipPage>{};
  var files = 0;
  try {
    for (final h in ZipDirectory().headers(input, files: false)) {
      final name = h.filename;
      if (name.endsWith('/')) continue;
      files++;
      final at = ZipPage(src, name,
          header: h.localHeaderOffset,
          packed: h.compressedSize,
          size: h.uncompressedSize,
          method: h.compressionMethod,
          flags: h.generalPurposeBitFlag,
          modified: modified);
      if (isImage(name)) {
        pages.add(at);
      } else if (texts.contains(name.toLowerCase())) {
        found[name.toLowerCase()] = at;
      }
    }
  } finally {
    input.closeSync();
  }
  pages.sort((a, b) => naturalCompare(a.name, b.name));
  return (pages, {for (final MapEntry(:key, :value) in found.entries) key: utf8.decode(readZipPage(value), allowMalformed: key != 'info.json')}, files);
}

/// Bigger pages are refused rather than inflated.
const maxPageBytes = 256 * 1024 * 1024;

/// Stored and deflated entries directly, anything else through the archive package.
Uint8List readZipPage(ZipPage z) {
  if (z.flags & 1 != 0) throw FormatException(tr('This page is encrypted'));
  if (z.size > maxPageBytes) throw FormatException(tr('This page is too large'));
  if (z.method != 0 && z.method != 8) return _readOther(z);
  final f = File(z.archive).openSync();
  try {
    f.setPositionSync(z.header);
    final h = f.readSync(30);
    final b = ByteData.sublistView(h);
    if (h.length < 30 || b.getUint32(0, Endian.little) != 0x04034b50) {
      throw FormatException(tr('This archive is damaged'));
    }
    final start = z.header + 30 + b.getUint16(26, Endian.little) + b.getUint16(28, Endian.little);
    if (start + z.packed > f.lengthSync()) throw FormatException(tr('This archive is damaged'));
    f.setPositionSync(start);
    final data = f.readSync(z.packed);
    return z.method == 0 ? data : _inflate(data);
  } finally {
    f.closeSync();
  }
}

Uint8List _inflate(Uint8List data) {
  final out = BytesBuilder(copy: false);
  final sink = ZLibDecoder(raw: true).startChunkedConversion(_Capped(out));
  sink
    ..add(data)
    ..close();
  return out.takeBytes();
}

class _Capped implements Sink<List<int>> {
  final BytesBuilder out;
  _Capped(this.out);
  @override
  void add(List<int> chunk) {
    if (out.length + chunk.length > maxPageBytes) throw FormatException(tr('This page is too large'));
    out.add(chunk);
  }

  @override
  void close() {}
}

Uint8List _readOther(ZipPage z) {
  final input = InputFileStream(z.archive);
  try {
    final f = ZipDecoder().decodeStream(input).files.where((f) => f.isFile && f.name == z.name).firstOrNull;
    if (f == null) throw FormatException(tr('Page not found in the archive'));
    return Uint8List.fromList(f.content);
  } finally {
    input.closeSync();
  }
}

int naturalCompare(String a, String b) {
  final re = RegExp(r'\d+|\D+');
  final x = re.allMatches(a.toLowerCase()).map((m) => m.group(0)!).toList();
  final y = re.allMatches(b.toLowerCase()).map((m) => m.group(0)!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final m = int.tryParse(x[i]), n = int.tryParse(y[i]);
    final c = m != null && n != null ? m.compareTo(n) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}
