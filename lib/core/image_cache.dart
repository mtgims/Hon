import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'image_size.dart';
import 'models.dart';
import 'net.dart';
import 'settings.dart';
import 'work.dart';

/// For thumbnails and streamed pages.
class ImageCacheDisk {
  final Directory dir;
  final Net net;
  final Settings settings;
  ImageCacheDisk(this.dir, this.net, this.settings);
  final _inflight = <String, _Fetch>{};

  File _f(String key) => File(p.join(dir.path, sha1.convert(key.codeUnits).toString()));

  /// Whether [key]'s picture is here already.
  bool has(String key) => _f(key).existsSync();

  /// The picture [key]'s place had under its last address, until the new one is in.
  File _before(String key) => File('${_f(key).path}.before');

  /// The key of a gallery's page [i], counted from 0.
  static String pageKey(Gallery g, int i) => '${g.key}#$i';

  /// The page as kept from reading it, already put together ([Source.fixPage]), if it came from [u].
  Future<Uint8List?> readPage(Gallery g, int i, Uri u) async {
    final f = _f(pageKey(g, i));
    try {
      if (!await f.exists()) return null;
      final kept = _Cached.read(await f.readAsBytes());
      return kept.from == _name(u) ? kept.bytes : null;
    } on FileSystemException {
      return null;
    }
  }

  /// A cover's address changed: what was fetched from [from] stands in for [to] until that has
  /// loaded, since the site may be out of reach.
  Future<void> moved(String from, String to) async {
    if (from.isEmpty || to.isEmpty || from == to || await _f(to).exists()) return;
    for (final old in [_f(from), _before(from)]) {
      if (!await old.exists()) continue;
      final part = await old.copy('${_before(to).path}.part');
      await part.rename(_before(to).path);
      return;
    }
  }

  /// [key] stays stable when the URL doesn't (some sites sign image URLs that expire). [fix]
  /// turns the download into the picture to keep (see [Source.fixPage]). Once every caller's
  /// [stop] has stopped (the reader closed, the cover left the screen), the download ends where
  /// it is and fails with [Stopped]; a caller without one keeps it going.
  ///
  /// With [check], a cached file is used only if it came from the address [check] gives now
  /// (compared by file name, as servers and signatures change), so a wrong file put there once
  /// doesn't stay. When [check] fails (offline) the cached file is used. [source], the source it
  /// is for, holds the request to that source's limits (see [SiteGate]).
  ///
  /// It tries as [tries] says, the first try being [attempt] (each asks [url] for the address
  /// again): a caller that tries again itself asks for one try at a time.
  Future<Uint8List> get(String key, Future<Uri> Function(int attempt) url,
      {Future<Uint8List> Function(Uri, Uint8List)? fix,
      Stop? stop,
      Future<Uri?> Function()? check,
      String? source,
      Retry tries = retries,
      int attempt = 0}) {
    if (_inflight[key] case final going? when !going.stop.stopped) {
      going.join(stop);
      return going.bytes;
    }
    final going = _Fetch()..join(stop);
    _inflight[key] = going;
    going.bytes = _get(key, url, fix, going.stop, check, source, tries, attempt).whenComplete(() {
      if (_inflight[key] == going) _inflight.remove(key);
    });
    return going.bytes;
  }

  Future<Uint8List> _get(String key, Future<Uri> Function(int) url, Future<Uint8List> Function(Uri, Uint8List)? fix,
      Stop stop, Future<Uri?> Function()? check, String? source, Retry tries, int attempt) async {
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
      return await _fetch(f, url, fix, stop, disk, source, tries, attempt);
    } on Stopped {
      rethrow;
    } on Exception catch (e) {
      // A file from before files said where they came from is kept when it can't be replaced;
      // one known to be from elsewhere isn't.
      if (kept != null && kept.from == null) return kept.bytes;
      final before = _before(key);
      if (disk && e is NetException && await before.exists()) return _Cached.read(await before.readAsBytes()).bytes;
      rethrow;
    }
  }

  /// Three tries, 1 s and 2 s apart, again only when the network failed.
  static const retries = Retry(3, when: _netFailed);
  static bool _netFailed(Object e) => e is NetException && e is! AskedToWait && e is! NetworkRefused;

  Future<Uint8List> _fetch(File f, Future<Uri> Function(int) url, Future<Uint8List> Function(Uri, Uint8List)? fix,
          Stop stop, bool disk, String? source, Retry tries, int first) =>
      tries.run((n) async {
        final attempt = first + n;
        final u = await stop.step(url(attempt));
        // These tries are the only ones: each asks the source for the address again.
        final r = await net.get(u, source: source, stop: stop, maxRetries: 0);
        if (r.noImage case final e?) throw e;
        final bytes = fix == null ? r.bytes : await fix(u, r.bytes);
        stop.check();
        // One that arrived cut off is shown, but asked for again the next time.
        if (disk && !cutOff(bytes)) {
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
          final before = File('${f.path}.before');
          if (await before.exists()) await before.delete();
        }
        return bytes;
      }, stop: stop);

  /// What a cached file's address is compared by: its file name, without the server or query.
  static String _name(Uri u) => u.path.split('/').lastWhere((s) => s.isNotEmpty, orElse: () => u.path);

  /// Down to the size set, the oldest first. What [keep] names stays, and doesn't count,
  /// unless nothing is to be kept (0 MB).
  Future<void> trim({Iterable<String> keep = const []}) async {
    if (!await dir.exists()) return;
    final max = settings.i('net.cacheMb') * 1024 * 1024;
    final kept = {if (max > 0) for (final k in keep) ...[_f(k).path, _before(k).path]};
    final files = <(File, FileStat)>[];
    var total = 0;
    await for (final e in dir.list()) {
      if (e is! File || kept.contains(e.path)) continue;
      final s = await e.stat();
      total += s.size;
      files.add((e, s));
    }
    files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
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

  /// So [key] is fetched anew the next time.
  Future<void> forget(String key) async {
    try {
      await _f(key).delete();
    } on FileSystemException {
      // It wasn't kept.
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

/// One download and everyone waiting for it. Its [stop] stops once every caller's has; a caller
/// without one keeps it going.
class _Fetch extends SharedStop {
  late final Future<Uint8List> bytes;
}
