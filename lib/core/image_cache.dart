import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'package:extension_engine/extension_engine.dart' show SlotDropped;

import 'net.dart';
import 'settings.dart';

/// An image nobody waits for any more.
class NotWanted implements Exception {
  const NotWanted();
}

/// For thumbnails and streamed pages.
class ImageCacheDisk {
  final Directory dir;
  final Net net;
  final Settings settings;
  ImageCacheDisk(this.dir, this.net, this.settings);
  // Each with whether any of its callers still wants it.
  final _inflight = <String, ({Future<Uint8List> bytes, List<bool Function()> wanted})>{};

  File _f(String key) => File(p.join(dir.path, sha1.convert(key.codeUnits).toString()));

  /// [key] stays stable when the URL doesn't (some sites sign image URLs that expire). [fix]
  /// turns the download into the picture to keep (see [Source.fixPage]). Once no caller is
  /// [wanted] any more (the reader closed), nothing more is asked of the site: it fails with
  /// [NotWanted].
  ///
  /// With [check], a cached file is used only if it came from the address [check] gives now
  /// (compared by file name, as servers and signatures change), so a wrong file put there once
  /// doesn't stay. When [check] fails (offline) the cached file is used. [source], the source it
  /// is for, holds the request to that source's limits (see [SiteGate]).
  Future<Uint8List> get(String key, Future<Uri> Function(int attempt) url,
      {Future<Uint8List> Function(Uri, Uint8List)? fix, bool Function()? wanted, Future<Uri?> Function()? check, String? source}) {
    final w = wanted ?? () => true;
    if (_inflight[key] case final going?) {
      going.wanted.add(w);
      return going.bytes;
    }
    final all = [w];
    final bytes = _get(key, url, fix, () => all.any((w) => w()), check, source).whenComplete(() => _inflight.remove(key));
    _inflight[key] = (bytes: bytes, wanted: all);
    return bytes;
  }

  Future<Uint8List> _get(String key, Future<Uri> Function(int) url, Future<Uint8List> Function(Uri, Uint8List)? fix,
      bool Function() wanted, Future<Uri?> Function()? check, String? source) async {
    final f = _f(key), disk = settings.i('net.cacheMb') > 0;
    _Cached? kept;
    if (disk && await f.exists()) {
      kept = _Cached.read(await f.readAsBytes());
      if (check == null) return kept.bytes;
      final Uri? now;
      try {
        now = await check();
      } on Exception {
        return kept.bytes;
      }
      if (now == null || kept.from == _name(now)) return kept.bytes;
    }
    try {
      return await _fetch(f, url, fix, wanted, disk, source);
    } on NotWanted {
      rethrow;
    } on Exception {
      // A file from before files said where they came from is kept when it can't be replaced;
      // one known to be from elsewhere isn't.
      if (kept != null && kept.from == null) return kept.bytes;
      rethrow;
    }
  }

  Future<Uint8List> _fetch(File f, Future<Uri> Function(int) url, Future<Uint8List> Function(Uri, Uint8List)? fix,
      bool Function() wanted, bool disk, String? source) async {
    for (var attempt = 0;; attempt++) {
      try {
        if (!wanted()) throw const NotWanted();
        final u = await url(attempt);
        if (!wanted()) throw const NotWanted();
        // These tries are the only ones: each asks the source for the address again.
        final Resp r;
        try {
          r = await net.get(u, source: source, wanted: wanted, maxRetries: 0);
        } on SlotDropped {
          throw const NotWanted();
        }
        if (r.status >= 400 || r.bytes.isEmpty) throw NetException('Image error ${r.status}');
        final bytes = fix == null ? r.bytes : await fix(u, r.bytes);
        if (disk) {
          await dir.create(recursive: true);
          final tmp = File('${f.path}.part');
          final out = await tmp.open(mode: FileMode.write);
          try {
            await out.writeFrom(_Cached.head(_name(u)));
            await out.writeFrom(bytes);
          } finally {
            await out.close();
          }
          await tmp.rename(f.path);
        }
        return bytes;
      } on NetException {
        if (attempt >= 2) rethrow;
        await Future<void>.delayed(Duration(seconds: 1 << attempt));
      }
    }
  }

  /// What a cached file's address is compared by: its file name, without the server or query.
  static String _name(Uri u) => u.path.split('/').lastWhere((s) => s.isNotEmpty, orElse: () => u.path);

  Future<void> trim() async {
    if (!await dir.exists()) return;
    final files = <(File, FileStat)>[];
    var total = 0;
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final s = await e.stat();
      total += s.size;
      files.add((e, s));
    }
    files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    final max = settings.i('net.cacheMb') * 1024 * 1024;
    for (final (f, s) in files) {
      if (total <= max) break;
      try {
        await f.delete();
        total -= s.size;
      } on FileSystemException {
        continue;
      }
    }
  }

  Future<void> clear() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}

/// A cached file: one line `HONIMG1 file-name` before the picture. Files from before have
/// none, and no picture format starts that way.
class _Cached {
  final Uint8List bytes;
  final String? from;
  const _Cached(this.bytes, this.from);

  static final _magic = Uint8List.fromList('HONIMG1 '.codeUnits);

  static Uint8List head(String name) => Uint8List.fromList([..._magic, ...utf8.encode(name), 10]);

  factory _Cached.read(Uint8List all) {
    if (all.length < _magic.length) return _Cached(all, null);
    for (var i = 0; i < _magic.length; i++) {
      if (all[i] != _magic[i]) return _Cached(all, null);
    }
    final end = all.indexOf(10, _magic.length);
    if (end < 0) return _Cached(all, null);
    return _Cached(Uint8List.sublistView(all, end + 1), utf8.decode(Uint8List.sublistView(all, _magic.length, end), allowMalformed: true));
  }
}
