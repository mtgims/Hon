import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'net.dart';
import 'package.dart';

/// For extension authors: the extension at [source] now and each time it changes, as a `.js` or
/// `.honx` file's bytes (see [ExtensionPackage.fromBytes]). [source] is a file path, a folder
/// laid out like a package (packed on every change), a `file:` link, or a link served from the
/// author's computer (plain HTTP is fine on this device and the local network, so a phone can
/// load from a laptop). Polls every [interval]; a failed read is reported as an error and
/// polling goes on.
Stream<Uint8List> watchExtension(String source, {Duration interval = const Duration(seconds: 1), NetConfig net = const NetConfig()}) {
  final uri = devUri(source);
  late StreamController<Uint8List> out;
  Timer? timer;
  String? lastHash;
  var lastStat = '';
  var busy = false;
  final client = uri.isScheme('file') ? null : netClient(net);

  Future<void> poll() async {
    if (busy) return;
    busy = true;
    try {
      final Uint8List code;
      if (client == null) {
        final path = uri.toFilePath();
        final st = await FileStat.stat(path);
        if (st.type == FileSystemEntityType.notFound) throw FileSystemException('Not found', path);
        if (st.type == FileSystemEntityType.directory) {
          final dir = Directory(path);
          final stamp = [
            for (final f in dir.listSync(recursive: true).whereType<File>()) '${f.path}:${f.statSync().modified.microsecondsSinceEpoch}:${f.lengthSync()}',
          ]..sort();
          if (stamp.join('|') == lastStat) return;
          lastStat = stamp.join('|');
          code = ExtensionPackage.fromDirectory(dir).encode();
        } else {
          final stamp = '${st.modified.microsecondsSinceEpoch}:${st.size}';
          if (stamp == lastStat) return;
          lastStat = stamp;
          code = await File(path).readAsBytes();
        }
      } else {
        final req = await client.getUrl(uri).timeout(const Duration(seconds: 10));
        req.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        final res = await req.close().timeout(const Duration(seconds: 10));
        if (res.statusCode != 200) {
          await res.drain<void>().catchError((_) {});
          throw HttpException('${uri.host} answered ${res.statusCode}', uri: uri);
        }
        final b = BytesBuilder(copy: false);
        await for (final chunk in res.timeout(const Duration(seconds: 10))) {
          b.add(chunk);
          if (b.length > ExtensionPackage.maxSize) throw HttpException('${uri.path} is too large', uri: uri);
        }
        code = b.takeBytes();
      }
      final hash = sha256.convert(code).toString();
      if (hash == lastHash) return;
      lastHash = hash;
      if (!out.isClosed) out.add(code);
    } catch (e, st) {
      // Report it once, then again only after it worked in between.
      if (lastHash != 'failed' && !out.isClosed) out.addError(e, st);
      lastHash = 'failed';
      lastStat = '';
    } finally {
      busy = false;
    }
  }

  out = StreamController<Uint8List>(
    onListen: () {
      unawaited(poll());
      timer = Timer.periodic(interval, (_) => unawaited(poll()));
    },
    onCancel: () {
      timer?.cancel();
      client?.close(force: true);
    },
  );
  return out.stream;
}

/// Checks a development source: a path or `file:` link, https anywhere, or http to this
/// device or the local network.
Uri devUri(String source) {
  final s = source.trim();
  final parsed = Uri.tryParse(s);
  if (parsed == null || !parsed.hasScheme || (parsed.scheme.length == 1 && Platform.isWindows)) return File(s).absolute.uri;
  if (parsed.isScheme('file') || parsed.isScheme('https')) return parsed;
  if (parsed.isScheme('http') && isLocalHost(parsed.host)) return parsed;
  throw ArgumentError('Load extensions in development from a file, from https, or over http from this device or '
      'the local network, not $source');
}

bool isLocalHost(String host) {
  final h = host.toLowerCase().replaceAll(RegExp(r'^\[|\]$'), '');
  if (h == 'localhost' || h.endsWith('.local')) return true;
  if (h.contains(':')) return h == '::1' || h.startsWith('fe80:') || h.startsWith('fd');
  final p = h.split('.').map(int.tryParse).toList();
  if (p.length != 4 || p.any((x) => x == null)) return false;
  final a = p[0]!, b = p[1]!;
  return a == 127 || a == 10 || (a == 192 && b == 168) || (a == 172 && b >= 16 && b <= 31) || (a == 169 && b == 254);
}
