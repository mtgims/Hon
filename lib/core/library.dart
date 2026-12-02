import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'models.dart';

const imageExts = {'.jpg', '.jpeg', '.png', '.gif', '.webp', '.avif', '.bmp'};
bool isImage(String path) => imageExts.contains(p.extension(path).toLowerCase());

class LibraryItem {
  final Gallery gallery;
  final String path; // folder or .cbz/.zip
  final DateTime added;
  LibraryItem(this.gallery, this.path, this.added);
  bool get isArchive => FileSystemEntity.isFileSync(path);
  bool get managed => gallery.source != 'local';
}

/// The library *is* the folder on disk. Anything readable dropped into it
/// (image folders, CBZ, ZIP) shows up; nothing is locked in a database.
class Library extends ChangeNotifier {
  final String Function() root;
  final String cacheDir;
  Library(this.root, this.cacheDir);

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
    byKey = {for (final i in found) i.gallery.key: i};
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
    var images = 0;
    for (final e in entries) {
      if (e is Directory && depth < 8) {
        await _scan(e, out, depth + 1);
      } else if (e is File) {
        final ext = p.extension(e.path).toLowerCase();
        if (isImage(e.path)) images++;
        if (ext == '.cbz' || ext == '.zip') {
          out.add(await _item(e.path, File('${e.path}.json'), p.basenameWithoutExtension(e.path), 0, e));
        }
      }
    }
    if (images > 0 && depth > 0) {
      out.add(await _item(d.path, File(p.join(d.path, 'info.json')), p.basename(d.path), images, d));
    }
  }

  Future<LibraryItem> _item(String path, File info, String name, int pages, FileSystemEntity e) async {
    Gallery? g;
    try {
      g = Gallery.fromJson(jsonDecode(await info.readAsString()) as Map<String, dynamic>);
    } on Exception {
      g = null;
    }
    g ??= Gallery(source: 'local', id: p.relative(path, from: root()), title: name, pages: pages);
    return LibraryItem(g, path, (await e.stat()).modified);
  }

  /// Page files in reading order; archives are unpacked to the cache once.
  Future<List<File>> pages(LibraryItem it) async {
    final Directory dir;
    if (it.isArchive) {
      dir = Directory(p.join(cacheDir, 'unpacked', sha1.convert(utf8.encode(it.path)).toString()));
      final stamp = File(p.join(dir.path, '.source'));
      final want = '${it.path}|${(await File(it.path).stat()).modified}';
      if (!await stamp.exists() || await stamp.readAsString() != want) {
        if (await dir.exists()) await dir.delete(recursive: true);
        await dir.create(recursive: true);
        final src = it.path, dst = dir.path;
        await Isolate.run(() => unpackImages(src, dst));
        await stamp.writeAsString(want);
      }
    } else {
      dir = Directory(it.path);
    }
    final files = [
      await for (final e in dir.list()) if (e is File && isImage(e.path)) e
    ]..sort((a, b) => naturalCompare(p.basename(a.path), p.basename(b.path)));
    return files;
  }

  Future<File?> cover(LibraryItem it) async {
    if (it.isArchive) {
      final c = File('${it.path}.cover');
      return await c.exists() ? c : null;
    }
    final f = await pages(it);
    return f.firstOrNull;
  }

  Future<void> delete(LibraryItem it) async {
    if (it.isArchive) {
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
    items.remove(it);
    byKey.remove(it.gallery.key);
    notifyListeners();
  }
}

/// Writes images under generated names, so archive paths cannot escape [dst].
void unpackImages(String src, String dst) {
  final input = InputFileStream(src);
  try {
    final files = ZipDecoder().decodeStream(input).files
        .where((f) => f.isFile && isImage(f.name))
        .toList()
      ..sort((a, b) => naturalCompare(a.name, b.name));
    for (var i = 0; i < files.length; i++) {
      File(p.join(dst, '${'$i'.padLeft(5, '0')}${p.extension(files[i].name).toLowerCase()}'))
          .writeAsBytesSync(files[i].content);
    }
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
