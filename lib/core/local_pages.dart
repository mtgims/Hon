import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart' hide ZLibDecoder;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'disk.dart';
import 'l10n.dart';

const imageExts = {'.jpg', '.jpeg', '.png', '.gif', '.webp', '.avif', '.bmp'};
bool isImage(String path) => imageExts.contains(p.extension(path).toLowerCase());

const archiveExts = {'.cbz', '.zip'};
bool isArchiveFile(String path) => archiveExts.contains(p.extension(path).toLowerCase());

bool isSeriesArt(String path) => isImage(path) && p.basenameWithoutExtension(path).toLowerCase() == 'cover';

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
  final input = openArchive(src);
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
  final input = openArchive(z.archive);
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
