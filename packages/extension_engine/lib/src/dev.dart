import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'net.dart';

/// For extension authors: the code at [source] now and each time it changes. [source] is a
/// file path, a `file:` link, or a link served from the author's computer (plain HTTP is fine
/// on this device and the local network, so a phone can load from a laptop). Polls every
/// [interval]; a failed read is reported as an error and polling goes on.
Stream<String> watchExtension(String source, {Duration interval = const Duration(seconds: 1), NetConfig net = const NetConfig()}) {
  final uri = devUri(source);
  late StreamController<String> out;
  Timer? timer;
  String? lastHash;
  var lastStat = '';
  var busy = false;
  final client = uri.isScheme('file') ? null : netClient(net);

  Future<void> poll() async {
    if (busy) return;
    busy = true;
    try {
      final String code;
      if (client == null) {
        final f = File.fromUri(uri);
        final st = await f.stat();
        if (st.type == FileSystemEntityType.notFound) throw FileSystemException('Not found', f.path);
        final stamp = '${st.modified.microsecondsSinceEpoch}:${st.size}';
        if (stamp == lastStat) return;
        lastStat = stamp;
        code = await f.readAsString();
      } else {
        final req = await client.getUrl(uri).timeout(const Duration(seconds: 10));
        req.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        final res = await req.close().timeout(const Duration(seconds: 10));
        if (res.statusCode != 200) {
          await res.drain<void>().catchError((_) {});
          throw HttpException('${uri.host} answered ${res.statusCode}', uri: uri);
        }
        code = await utf8.decodeStream(res).timeout(const Duration(seconds: 10));
      }
      final hash = sha256.convert(utf8.encode(code)).toString();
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

  out = StreamController<String>(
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
