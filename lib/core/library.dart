import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart' hide ZLibDecoder;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'models.dart';
import 'naming.dart';
import 'generation.dart';

const imageExts = {'.jpg', '.jpeg', '.png', '.gif', '.webp', '.avif', '.bmp'};
bool isImage(String path) => imageExts.contains(p.extension(path).toLowerCase());

/// A series folder's cover image (cover.jpg, cover.png...), not a page.
/// Android's media scanner skips a folder holding `.nomedia`, and everything under it.
Future<void> markNoMedia(String root, bool on) async {
  final f = File(p.join(root, '.nomedia'));
  try {
    if (on) {
      if (!await f.exists()) await (await f.create(recursive: true)).writeAsBytes(const []);
    } else if (await f.exists()) {
      await f.delete();
    }
  } on FileSystemException {
    // A library folder Hon can't write to: gallery apps may list it.
  }
}

bool isSeriesArt(String path) => isImage(path) && p.basenameWithoutExtension(path).toLowerCase() == 'cover';

class LibraryItem {
  final Gallery gallery;
  final String path; // folder or .cbz/.zip
  final DateTime added;
  final ZipPage? first; // an archive's page 1, found while scanning
  final File? art; // a series' own cover, saved in its folder


  /// A series' saved chapters, in reading order; empty for anything else.
  final List<LibraryItem> chapters;
  LibraryItem(this.gallery, this.path, this.added, {this.first, this.art, this.chapters = const []});
  bool get isArchive => FileSystemEntity.isFileSync(path);
  bool get isSeries => gallery.isSeries;
  bool get managed => gallery.source != 'local';
}

/// A page read where it lies: a file in a folder, or an entry inside a CBZ.
/// Nothing is unpacked or copied.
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

/// An image inside a zip, located from the central directory.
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

/// The library *is* the folder on disk. Anything readable dropped into it
/// (image folders, CBZ, ZIP) shows up; nothing is locked in a database.
class Library extends ChangeNotifier with Generation {
  final String Function() root;
  Library(this.root);

  List<LibraryItem> items = [];
  Map<String, LibraryItem> byKey = {};
  bool scanning = false;

  Future<void>? _running;
  bool _again = false;

  /// Coalesces calls; a call made during a scan triggers one more pass, and
  /// every caller's future completes after its files were seen.
  Future<void> scan() {
    if (_running != null) {
      _again = true;
      return _running!;
    }
    return _running = () async {
      do {
        _again = false;
        await _scanOnce();
      } while (_again);
    }()
        .whenComplete(() => _running = null);
  }

  Future<void> _scanOnce() async {
    scanning = true;
    notifyListeners();
    final found = <LibraryItem>[];
    try {
      final dir = Directory(root());
      if (await dir.exists()) await _scan(dir, found, 0);
    } on FileSystemException {
      // Unreadable folder: show what could be read.
    }
    found.sort((a, b) => b.added.compareTo(a.added));
    items = found;
    byKey = {
      for (final i in found) ...{
        for (final c in i.chapters) c.gallery.key: c,
        i.gallery.key: i,
      },
    };
    scanning = false;
    notifyListeners();
  }

  Future<void> _scan(Directory d, List<LibraryItem> out, int depth) async {
    final List<FileSystemEntity> entries;
    try {
      entries = await d.list(followLinks: false).toList();
    } on FileSystemException {
      return;
    }
    if (entries.any((e) => p.basename(e.path) == '.incomplete')) return;
    final series = depth > 0 ? await _seriesInfo(entries) : null;
    if (series != null) {
      final it = await _series(d, series, entries);
      if (it.chapters.isNotEmpty) out.add(it);
      return;
    }
    var images = 0;
    for (final e in entries) {
      if (e is Directory && depth < 8) {
        await _scan(e, out, depth + 1);
      } else if (e is File) {
        final ext = p.extension(e.path).toLowerCase();
        if (isImage(e.path)) images++;
        if (ext == '.cbz' || ext == '.zip') out.add(await _archive(e));
      }
    }
    if (images > 0 && depth > 0) {
      out.add(await _item(d.path, File(p.join(d.path, 'info.json')), p.basename(d.path), images, d));
    }
  }

  /// The series a folder's info.json describes, if it is one.
  Future<Gallery?> _seriesInfo(List<FileSystemEntity> entries) async {
    final info = entries.whereType<File>().where((e) => p.basename(e.path) == 'info.json').firstOrNull;
    if (info == null || entries.any((e) => e is File && isImage(e.path) && !isSeriesArt(e.path))) return null;
    try {
      final g = Gallery.fromJson(jsonDecode(await info.readAsString()) as Map<String, dynamic>);
      return g.isSeries ? g : null;
    } on Exception {
      return null;
    }
  }

  /// A series folder: each image folder or archive inside it is a chapter.
  Future<LibraryItem> _series(Directory d, Gallery g, List<FileSystemEntity> entries) async {
    final chapters = <LibraryItem>[];
    for (final e in entries) {
      if (e is Directory) {
        // Chapters are one level down; anything deeper is ignored, as is a chapter still downloading.
        final inside = await e.list(followLinks: false).toList().catchError((Object _) => <FileSystemEntity>[]);
        if (inside.any((x) => p.basename(x.path) == '.incomplete')) continue;
        final images = inside.where((x) => x is File && isImage(x.path)).length;
        if (images > 0) chapters.add(await _item(e.path, File(p.join(e.path, 'info.json')), p.basename(e.path), images, e));
      } else if (e is File && const {'.cbz', '.zip'}.contains(p.extension(e.path).toLowerCase())) {
        chapters.add(await _archive(e));
      }
    }
    sortChapters(chapters, g);
    // By its chapters: saving the cover later must not make it look newly added.
    var added = chapters.isEmpty ? (await d.stat()).modified : chapters.first.added;
    for (final c in chapters) {
      if (c.added.isAfter(added)) added = c.added;
    }
    final art = entries.whereType<File>().where((e) => isSeriesArt(e.path)).firstOrNull;
    return LibraryItem(g, d.path, added, art: art, chapters: chapters);
  }

  Future<LibraryItem> _item(String path, File info, String name, int pages, FileSystemEntity e, {ZipPage? first}) async {
    Gallery? g;
    try {
      g = Gallery.fromJson(jsonDecode(await info.readAsString()) as Map<String, dynamic>);
    } on Exception {
      g = null;
    }
    g ??= Gallery(source: 'local', id: p.relative(path, from: root()), title: name, pages: pages);
    // It holds pages, whatever its info.json says.
    if (g.isSeries) g.kind = 'gallery';
    return LibraryItem(g, path, (await e.stat()).modified, first: first);
  }

  /// A CBZ is one file: its details are the info.json inside, so it can be moved alone.
  // What each archive held when it was last read, so a scan (one after every finished
  // download) only opens archives that changed.
  final _summaries = <String, ({int size, DateTime modified, ArchiveSummary? sum})>{};

  Future<LibraryItem> _archive(File f) async {
    final src = f.path;
    final stat = await f.stat();
    final known = _summaries[src];
    if (known != null && known.size == stat.size && known.modified == stat.modified) {
      return _fromSummary(f, known.sum, stat.modified, tidy: false);
    }
    ArchiveSummary? sum;
    try {
      sum = await _inIsolate(archiveSummary, src);
    } on Object {
      sum = null; // unreadable archive: still listed, by its name
    }
    _summaries[src] = (size: stat.size, modified: stat.modified, sum: sum);
    return _fromSummary(f, sum, stat.modified);
  }

  Future<LibraryItem> _fromSummary(File f, ArchiveSummary? sum, DateTime modified, {bool tidy = true}) async {
    final src = f.path;
    Gallery? g;
    if (sum?.info case final inside?) {
      try {
        g = Gallery.fromJson(jsonDecode(inside) as Map<String, dynamic>);
      } on Exception {
        g = null;
      }
    }
    if (g != null) {
      if (tidy) await _tidy(src, g, sum!.first);
      if (g.isSeries) g.kind = 'gallery';
      return LibraryItem(g, src, modified, first: sum!.first);
    }
    // Older downloads kept the details beside the archive.
    return _item(src, File('$src.json'), p.basenameWithoutExtension(src), 0, f, first: sum?.first);
  }

  /// Older versions wrote copies beside each CBZ: name.cbz.json (the same details as the
  /// info.json inside) and name.cbz.cover (page 1). Only removed when they are exactly that.
  Future<void> _tidy(String src, Gallery inside, ZipPage? first) async {
    try {
      final json = File('$src.json');
      if (await json.exists()) {
        final beside = Gallery.fromJson(jsonDecode(await json.readAsString()) as Map<String, dynamic>);
        if (beside.key == inside.key) await json.delete();
      }
      final cover = File('$src.cover');
      if (first != null && await cover.exists() && await cover.length() == first.size) {
        final page1 = await first.read();
        final bytes = await cover.readAsBytes();
        if (listEquals(page1, bytes)) await cover.delete();
      }
    } on Object {
      // Leave anything that can't be checked.
    }
  }

  /// Pages in reading order, read in place: an archive's are entries of the zip.
  Future<List<LocalPage>> pages(LibraryItem it) async {
    if (it.isSeries) return const [];
    if (it.isArchive) return _inIsolate(archivePages, it.path);
    final files = [
      await for (final e in Directory(it.path).list()) if (e is File && isImage(e.path)) e
    ]..sort((a, b) => naturalCompare(p.basename(a.path), p.basename(b.path)));
    return [for (final f in files) FilePage(f)];
  }

  /// Page 1. For an archive it was found while scanning, so nothing is opened again.
  /// A series shows its own cover, or else its first saved chapter's.
  Future<LocalPage?> cover(LibraryItem it) async {
    if (it.art case final art?) return FilePage(art);
    if (it.isSeries) return it.chapters.isEmpty ? null : cover(it.chapters.first);
    if (!it.isArchive) return (await pages(it)).firstOrNull;
    final old = File('${it.path}.cover');
    if (await old.exists()) return FilePage(old);
    return it.first;
  }

  /// Saves [bytes] as the cover of the series in [folder], unless it has one. Returns whether it wrote it.
  Future<bool> saveArt(String folder, List<int> bytes, String url) async {
    final ext = imageExt(bytes, url);
    if (ext.isEmpty) return false;
    final dir = Directory(folder);
    if (!await dir.exists()) return false;
    await for (final e in dir.list(followLinks: false)) {
      if (e is File && isSeriesArt(e.path)) return false;
    }
    final tmp = File(p.join(folder, 'cover.part'));
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(p.join(folder, 'cover.$ext'));
    return true;
  }

  Future<void> delete(LibraryItem it) async {
    final parent = items.where((s) => s.chapters.contains(it)).firstOrNull;
    // The last chapter takes its series with it.
    if (parent != null && parent.chapters.length == 1) return delete(parent);
    await _deleteFiles(it);
    parent?.chapters.remove(it);
    items.remove(it);
    byKey.remove(it.gallery.key);
    for (final c in it.chapters) {
      byKey.remove(c.gallery.key);
    }
    notifyListeners();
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
      // Only the pages and our metadata, so unrelated files or galleries
      // nested in the same folder survive.
      await for (final e in Directory(it.path).list(followLinks: false)) {
        if (e is File && (isImage(e.path) || p.basename(e.path) == 'info.json')) {
          await e.delete();
        }
      }
      if (await Directory(it.path).list().isEmpty) await Directory(it.path).delete();
    }
  }

  /// Older versions unpacked every opened archive into the cache and copied its cover
  /// out; pages are read from inside the archive now.
  static Future<void> dropOldCaches(String cacheDir) async {
    for (final d in ['unpacked', 'covers']) {
      try {
        await Directory(p.join(cacheDir, d)).delete(recursive: true);
      } on FileSystemException {
        // Not there, or busy: nothing reads it any more.
      }
    }
  }
}

/// Reading order: the chapters [series] lists, by number when each of them has one, else in
/// its order; then the ones it doesn't list (added by hand), by name.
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

// Top level, so the closure sent to the isolate can't pick up the Library.
Future<T> _inIsolate<T>(T Function(String) f, String arg) => Isolate.run(() => f(arg));

typedef ArchiveSummary = ({String? info, ZipPage? first});

/// The info.json at the top of a CBZ, if it has one, and its first page.
ArchiveSummary archiveSummary(String src) {
  final (pages, info) = _index(src, info: true);
  return (info: info, first: pages.firstOrNull);
}

/// A CBZ's images in reading order, from its central directory.
List<ZipPage> archivePages(String src) => _index(src).$1;

(List<ZipPage>, String?) _index(String src, {bool info = false}) {
  final modified = File(src).lastModifiedSync().millisecondsSinceEpoch;
  final input = InputFileStream(src);
  final pages = <ZipPage>[];
  ZipPage? json;
  try {
    for (final h in ZipDirectory().headers(input, files: false)) {
      final name = h.filename;
      if (name.endsWith('/')) continue;
      final at = ZipPage(src, name,
          header: h.localHeaderOffset,
          packed: h.compressedSize,
          size: h.uncompressedSize,
          method: h.compressionMethod,
          flags: h.generalPurposeBitFlag,
          modified: modified);
      if (isImage(name)) {
        pages.add(at);
      } else if (info && name == 'info.json') {
        json = at;
      }
    }
  } finally {
    input.closeSync();
  }
  pages.sort((a, b) => naturalCompare(a.name, b.name));
  return (pages, json == null ? null : utf8.decode(readZipPage(json)));
}

/// Pages bigger than this are refused rather than inflated.
const maxPageBytes = 256 * 1024 * 1024;

/// Reads one entry: stored and deflated ones directly, anything else through the
/// archive package.
Uint8List readZipPage(ZipPage z) {
  if (z.flags & 1 != 0) throw const FormatException('This page is encrypted');
  if (z.size > maxPageBytes) throw const FormatException('This page is too large');
  if (z.method != 0 && z.method != 8) return _readOther(z);
  final f = File(z.archive).openSync();
  try {
    f.setPositionSync(z.header);
    final h = f.readSync(30);
    final b = ByteData.sublistView(h);
    if (h.length < 30 || b.getUint32(0, Endian.little) != 0x04034b50) {
      throw const FormatException('This archive is damaged');
    }
    final start = z.header + 30 + b.getUint16(26, Endian.little) + b.getUint16(28, Endian.little);
    if (start + z.packed > f.lengthSync()) throw const FormatException('This archive is damaged');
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
    if (out.length + chunk.length > maxPageBytes) throw const FormatException('This page is too large');
    out.add(chunk);
  }

  @override
  void close() {}
}

Uint8List _readOther(ZipPage z) {
  final input = InputFileStream(z.archive);
  try {
    final f = ZipDecoder().decodeStream(input).files.where((f) => f.isFile && f.name == z.name).firstOrNull;
    if (f == null) throw const FormatException('Page not found in the archive');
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
