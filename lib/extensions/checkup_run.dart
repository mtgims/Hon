import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:extension_engine/extension_engine.dart' show DartTransport, Transport, sendFollowing;
import 'package:flutter/foundation.dart';

import '../core/background.dart';
import '../core/l10n.dart';
import '../core/net.dart';
import '../core/work.dart';
import '../sources/source.dart';
import 'checkup.dart';
import 'checkup_look.dart';
import 'extension_source.dart';
import 'extensions.dart';

typedef CheckupFetch = Future<Uint8List> Function(ExtensionSource s, Uri u);

/// Images as the reader gets them: through Hon's network (the extension's headers and cookies),
/// then the extension's [ExtensionSource.fixPage]. A server that asks to slow down isn't waited
/// for: it can ask for an hour, for each image.
CheckupFetch netFetch(Net net) => (s, u) => Retry(net.retries + 1, when: (e) => e is NetException).run((_) async {
      final Resp r;
      try {
        r = await net.get(u, source: s.id, maxRetries: 0);
      } on AskedToWait catch (e) {
        throw SourceException(e.message, code: 'limit');
      }
      if (r.status >= 500) throw NetException('HTTP ${r.status} for $u', r.status);
      return s.fixPage(u, imageOf(r.status, r.bytes, u));
    });

String platformName() {
  final v = Platform.operatingSystemVersion;
  return '${Platform.operatingSystem} ${v.length > 60 ? v.substring(0, 60) : v}';
}

/// Checks [sources], [jobs] side by side, keeping Hon running with the screen off meanwhile
/// ([otherWork]). Kept apart from the screen so a run asked for from a file (see
/// [runCheckupRequest]) works the same.
class CheckupRun extends ChangeNotifier {
  final List<ExtensionSource> sources;
  final results = <String, Checkup>{};
  bool running = false, _disposed = false;
  var _stop = Stop();
  /// Images, usually [netFetch]; and something to do before each source's checkup (told the seed
  /// that picks its sampled chapters).
  final CheckupFetch fetch;
  final Future<void> Function(ExtensionSource s, int seed)? before;
  /// After each source's checkup, as a run can be stopped or cut off before the end.
  final Future<void> Function()? after;
  /// One for times that compare with another run's: checkups side by side slow each other.
  final int jobs;
  /// [checkSource]'s quick checkup.
  final bool quick;
  /// By extension, what a person found right; when given, each checkup also looks ([checkSource]'s
  /// `known`).
  final Map<String, List<SeenTitle>>? known;
  CheckupRun(this.sources, {required this.fetch, this.before, this.after, this.jobs = 4, this.quick = false, this.known});

  Future<void> start({Iterable<String>? only}) async {
    if (running) return;
    running = true;
    _stop = Stop();
    final list = [for (final s in sources) if (only == null || only.contains(s.id)) s];
    for (final s in list) {
      results.remove(s.id);
    }
    _changed();
    try {
      await _check(list);
    } finally {
      running = false;
      if (otherWork.value == _notice) otherWork.value = null;
      _changed();
    }
  }

  String? _notice;

  Future<void> _check(List<ExtensionSource> list) async {
    var started = 0;
    Future<void> afterAll = Future.value();
    final stop = _stop;
    await checkApart(list, jobs: jobs, stop: stop, hosts: (s) => checkupHosts(s.ext.manifest), check: (s, _) async {
      otherWork.value = _notice = tr('Checking {at} of {n}', {'at': ++started, 'n': list.length});
      final seed = Random().nextInt(1 << 31);
      await before?.call(s, seed);
      await checkSource(s, fetch: (u) => fetch(s, u), seed: seed, quick: quick, known: known == null ? null : known![s.id] ?? const [], cancelled: () => stop.stopped, onChange: (c) {
        results[s.id] = c;
        _changed();
      });
      // One at a time: they write the same report.
      await (afterAll = afterAll.then((_) => after?.call()));
    });
  }

  /// The screen may close while a step still waits on the site.
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stop.stop();
    super.dispose();
  }

  void stop() => _stop.stop();

  /// [hon]: Hon's version.
  String text(String hon) => checkupText([for (final s in sources) ?results[s.id]], hon: hon, platform: platformName());

  Map<String, Object?> json(String hon) => {
        'hon': hon,
        'platform': platformName(),
        'checkups': [for (final s in sources) if (results[s.id] case final c?) c.toJson()],
      };
}

/// `checkup-request.json` in the folder Hon looks in for automated runs: every installed
/// extension, or the `.js`/`.honx` files it lists beside it (tried without installing them).
/// Writes `checkup-report.json` and `.txt` there, then removes the request. With `known` (titles by
/// extension, as `looks/` has them), what each extension showed goes in `looks/<id>.json`, pictures
/// included. [hon]: Hon's version.
Future<void> runCheckupRequest(Directory dir, {required Extensions extensions, required Net net, required String hon}) async {
  final req = File('${dir.path}/checkup-request.json');
  if (_requested || !await req.exists()) return;
  _requested = true;
  try {
    await _runRequest(dir, req, extensions, net, hon);
  } finally {
    _requested = false;
  }
}

/// Titles by extension from JSON; null when [j] isn't that.
Map<String, List<SeenTitle>>? knownAnswers(Object? j) => j is! Map
    ? null
    : {
        for (final MapEntry(:key, :value) in j.entries)
          if (value is List) '$key': [for (final t in value) ?SeenTitle.parse(t)],
      };

bool _requested = false;

Future<void> _runRequest(Directory dir, File req, Extensions ext, Net net, String hon) async {
  Object? body;
  try {
    body = jsonDecode(await req.readAsString());
  } on FormatException {
    body = null;
  }
  await req.delete();
  final files = body is Map && body['files'] is List ? [for (final f in body['files'] as List) '$f'] : const <String>[];
  final problems = <String>[];
  // Installed sources were built before any proxy was set, so only tried files are recorded.
  final record = body is Map ? body['record'] : null;
  if (record != null && files.isEmpty) problems.add(tr('record: only files listed in the request can be recorded; checked without recording'));
  final rec = files.isEmpty ? null : _Recording.from(record, problems, net);
  final check = ext.browserCheck, browse = ext.browserRun;
  if (rec != null) {
    ext
      ..trustedCertificates = rec.ca
      ..proxyOverride = rec.proxy;
    if (check != null) {
      ext.browserCheck = (name, url, cookies, {required show, required person, required plain, required onScreen}) async {
        final got = await check(name, url, cookies, show: show, person: person, plain: plain, onScreen: onScreen);
        if (got != null) await rec.tell('check', {'host': url.host, 'cookies': got.cookies, 'userAgent': got.userAgent});
        return got;
      };
    }
    if (browse != null) {
      ext.browserRun = (r, {required cookie, required owner, required plain}) async {
        final got = await browse(r, cookie: cookie, owner: owner, plain: plain);
        await rec.tell('run', {'url': '${r.url}', 'expression': r.expression, 'result': got});
        return got;
      };
    }
  }
  try {
    // A recording proxy tells one extension's answers from another's by when they came: one at a time.
    final jobs = rec != null ? 1 : (body is Map && body['jobs'] is int ? body['jobs'] as int : 4);
    await _runFiles(dir, files, problems, rec, ext, net, hon, jobs: jobs, quick: body is Map && body['quick'] == true, known: body is Map ? knownAnswers(body['known']) : null);
  } finally {
    ext
      ..trustedCertificates = null
      ..proxyOverride = null
      ..browserCheck = check
      ..browserRun = browse;
    rec?.close();
  }
}

Future<void> _runFiles(Directory dir, List<String> files, List<String> problems, _Recording? rec, Extensions ext, Net net, String hon,
    {required int jobs, required bool quick, Map<String, List<SeenTitle>>? known}) async {
  final trials = <ExtensionSource>[];
  for (final f in files) {
    try {
      trials.add(await ext.trial(await File('${dir.path}/$f').readAsBytes()));
    } catch (e) {
      problems.add('$f: $e');
    }
  }
  late final CheckupRun run;
  // The report so far goes beside the request after each extension, under another name: a run
  // cut off still leaves what it checked, and the finished report's name says it is done.
  Future<void> write(String name) async {
    final json = run.json(hon)..['problems'] = problems;
    if (rec != null) json['recordedThrough'] = rec.proxy;
    await writeReport(dir, name, const JsonEncoder.withIndent(' ').convert(json), [run.text(hon), ...problems].join('\n'));
  }

  run = CheckupRun(files.isEmpty ? ext.running.toList() : trials,
      jobs: jobs,
      quick: quick,
      known: known,
      fetch: rec?.fetch ?? netFetch(net),
      before: rec == null ? null : (s, seed) => rec.tell('start', {'id': s.id, 'version': '${s.ext.manifest['version'] ?? ''}', 'seed': seed}),
      after: () async {
        for (final c in run.results.values) {
          if (!c.done || c.look == null) continue;
          await Directory('${dir.path}/looks').create();
          await File('${dir.path}/looks/${c.source}.json').writeAsString(jsonEncode(c.lookJson()), flush: true);
          c.look = null;
        }
        await write('checkup-partial');
      });
  try {
    await run.start();
    await write('checkup-report');
    for (final f in [File('${dir.path}/checkup-partial.json'), File('${dir.path}/checkup-partial.txt')]) {
      if (await f.exists()) await f.delete();
    }
  } finally {
    for (final t in trials) {
      await ext.endTrial(t);
    }
  }
}

/// [name].txt, then [name].json, each renamed into place once written: scripts that wait for the
/// `.json` find it whole, with its `.txt` already there.
@visibleForTesting
Future<void> writeReport(Directory dir, String name, String json, String text) async {
  for (final (ext, content) in [('txt', text), ('json', json)]) {
    final tmp = File('${dir.path}/$name.$ext.part');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename('${dir.path}/$name.$ext');
  }
}

/// A checkup recorded by the extensions repo's tape proxy (`tool/device_checkup.sh --record`):
/// for this run only, the extensions tried and the checkup's images go through [proxy] on this
/// device (adb reverse), trusting [ca], and passed browser checks and hidden-page results are
/// told to it, so a replay needs no browser.
class _Recording {
  final String proxy;
  final List<int> ca;
  final Net net;
  final Transport _http;
  _Recording(this.proxy, this.ca, this.net) : _http = DartTransport(proxy: proxy, trustedCertificates: ca);

  /// Only a proxy on this device: the CA lets it read everything the extensions send.
  static _Recording? from(Object? r, List<String> problems, Net net) {
    if (r is! Map) return null;
    final proxy = '${r['proxy'] ?? ''}', ca = '${r['ca'] ?? ''}';
    if (!RegExp(r'^(127\.0\.0\.1|localhost):\d{1,5}$').hasMatch(proxy) || !ca.contains('BEGIN CERTIFICATE')) {
      problems.add(tr('record: needs a proxy on 127.0.0.1 and its CA; checked without recording'));
      return null;
    }
    try {
      return _Recording(proxy, utf8.encode(ca), net);
    } on TlsException catch (e) {
      problems.add('record: ${e.message}; checked without recording');
      return null;
    }
  }

  Future<void> tell(String what, Map<String, Object?> data) async {
    try {
      final res = await _http.send('POST', Uri.parse('http://hon-tape.invalid/$what'), {'content-type': 'application/json'},
          utf8.encode(jsonEncode(data)), net.timeout);
      await res.drain();
    } catch (_) {
      // A recording that misses something only replays worse; the checkup itself goes on.
    }
  }

  Future<Uint8List> fetch(ExtensionSource s, Uri u) async {
    final (_, res) = await sendFollowing(
        _http, 'GET', u, (u) => {if (net.userAgent.isNotEmpty) 'user-agent': net.userAgent, ...net.authHeaders(u)},
        timeout: net.timeout, allowInsecure: true);
    final bytes = await res.readAll(net.maxBytes, stall: net.timeout);
    return s.fixPage(u, imageOf(res.status, bytes, u));
  }

  void close() => _http.close();
}
