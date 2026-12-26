import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';

import 'l10n.dart';
import 'local_pages.dart';
import 'work.dart';

const _chunk = 1 << 20;

/// Puts [info] in the archive at [path], which must not have one. False, with nothing changed, when
/// only [copyArchive] can.
Future<bool> describeArchive(String path, String info) async {
  // Neither emptied nor only added to.
  final f = await File(path).open(mode: FileMode.append);
  try {
    final end = await _directoryOf(f, await f.length());
    if (end == null) return false;
    await f.truncate(end.offset);
    await f.setPosition(end.offset);
    await f.writeFrom(_tail(utf8.encode(info), end));
    await f.flush();
    return true;
  } finally {
    await f.close();
  }
}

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
