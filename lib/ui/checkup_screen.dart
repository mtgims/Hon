import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:extension_engine/extension_engine.dart' show DartTransport, Transport, sendFollowing;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app.dart';
import '../core/background.dart';
import '../core/l10n.dart';
import '../extensions/checkup.dart';
import '../extensions/extension_source.dart';
import '../extensions/protocol.dart';
import 'about_screen.dart';
import 'blacklist_screen.dart' show exportText;
import 'desktop.dart';
import 'feed.dart' show openCheckButton;
import 'tokens.dart';
import 'widgets.dart';

/// An image as the reader gets it: through Hon's network (the extension's headers and cookies),
/// then the extension's [ExtensionSource.fixPage].
Future<Uint8List> appFetch(ExtensionSource s, Uri u) async {
  final r = await app.net.get(u);
  if (r.status >= 400 || r.bytes.isEmpty) throw Exception('HTTP ${r.status} for $u');
  return s.fixPage(u, r.bytes);
}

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
  bool running = false, _stop = false, _disposed = false;
  /// Images another way than [appFetch], and something to do before each source's checkup
  /// (told the seed that picks its sampled chapters).
  final Future<Uint8List> Function(ExtensionSource s, Uri u)? fetch;
  final Future<void> Function(ExtensionSource s, int seed)? before;
  /// After each source's checkup, as a run can be stopped or cut off before the end.
  final Future<void> Function()? after;
  /// One for times that compare with another run's: checkups side by side slow each other.
  final int jobs;
  /// [checkSource]'s quick checkup.
  final bool quick;
  CheckupRun(this.sources, {this.fetch, this.before, this.after, this.jobs = 4, this.quick = false});

  Future<void> start({Iterable<String>? only}) async {
    if (running) return;
    running = true;
    _stop = false;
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

  /// Each worker takes the next source that shares no host with one being checked: sites on the
  /// same servers (a shared image host) never get two checkups at once.
  Future<void> _check(List<ExtensionSource> list) async {
    final left = [...list], busy = <Set<String>>[];
    final hosts = {for (final s in list) s: _hostsOf(s)};
    var freed = Completer<void>(), started = 0;
    Future<void> afterAll = Future.value();
    Future<void> worker() async {
      while (!_stop && left.isNotEmpty) {
        final i = left.indexWhere((s) => !busy.any((b) => _share(b, hosts[s]!)));
        if (i < 0) {
          await freed.future;
          continue;
        }
        final s = left.removeAt(i), mine = hosts[s]!;
        busy.add(mine);
        otherWork.value = _notice = tr('Checking {at} of {n}', {'at': ++started, 'n': list.length});
        try {
          final seed = Random().nextInt(1 << 31);
          await before?.call(s, seed);
          final f = fetch;
          await checkSource(s, fetch: (u) => f == null ? appFetch(s, u) : f(s, u), seed: seed, quick: quick, cancelled: () => _stop, onChange: (c) {
            results[s.id] = c;
            _changed();
          });
          // One at a time: they write the same report.
          await (afterAll = afterAll.then((_) => after?.call()));
        } finally {
          busy.remove(mine);
          final f = freed;
          freed = Completer();
          f.complete();
        }
      }
    }

    await Future.wait([for (var w = 0; w < jobs.clamp(1, max(1, list.length)); w++) worker()]);
  }

  static Set<String> _hostsOf(ExtensionSource s) => {
        for (final key in const ['hosts', 'fetchHosts'])
          if (s.ext.manifest[key] case final List l)
            for (final h in l)
              if ('$h'.replaceFirst('*.', '') case final x when x.contains('.') && !x.endsWith('.')) x,
      };

  static bool _share(Set<String> a, Set<String> b) => a.any((x) => b.any((y) => x == y || x.endsWith('.$y') || y.endsWith('.$x')));

  /// The screen may close while a step still waits on the site.
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stop = true;
    super.dispose();
  }

  void stop() => _stop = true;

  Future<String> text() async => checkupText([for (final s in sources) ?results[s.id]],
      hon: (await AppInfo.get()).version, platform: platformName());

  Future<Map<String, Object?>> json() async => {
        'hon': (await AppInfo.get()).version,
        'platform': platformName(),
        'checkups': [for (final s in sources) if (results[s.id] case final c?) c.toJson()],
      };
}

/// Every installed extension's checkup, or only [only]'s.
class CheckupScreen extends StatefulWidget {
  final List<String>? only;
  const CheckupScreen({super.key, this.only});
  @override
  State<CheckupScreen> createState() => _CheckupScreenState();
}

class _CheckupScreenState extends State<CheckupScreen> {
  late final run = CheckupRun([
    for (final s in app.sources.values)
      if (s is ExtensionSource && (widget.only == null || widget.only!.contains(s.id))) s,
  ]);

  @override
  void initState() {
    super.initState();
    unawaited(run.start());
  }

  @override
  void dispose() {
    run
      ..stop()
      ..dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final stamp = DateTime.now().toIso8601String().substring(0, 16).replaceAll(':', '-');
    final path = await exportText('hon-checkup-$stamp.txt', await run.text());
    if (path != null && mounted) toast(context, tr('Saved to {path}', {'path': path}));
  }

  Future<void> _report(ExtensionSource s, Checkup c) async {
    final support = supportOf(s.ext.manifest);
    if (support == null) return;
    final info = await AppInfo.get();
    final body = '<!-- What were you doing, and what happened? -->\n\n\n'
        '```\n${checkupText([c], hon: info.version, platform: platformName())}```\n';
    final link = reportLink(support, '${c.name} ${c.version}: ${_failed(c)}', body);
    await Clipboard.setData(ClipboardData(text: body));
    await launchUrl(link, mode: LaunchMode.externalApplication);
  }

  String _failed(Checkup c) =>
      [for (final s in c.steps) if (s.status == CheckStatus.fail || s.status == CheckStatus.warn) s.name.toLowerCase()].join(', ');

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: run,
        builder: (context, _) {
          final desk = isDesktop(context);
          final done = run.results.values.where((c) => c.done).length;
          return Pane(
            title: widget.only?.length == 1 ? tr('Check {name}', {'name': run.sources.firstOrNull?.name ?? ''}) : tr('Check extensions'),
            subtitle: run.running ? tr('Checking {at} of {n}', {'at': done + 1, 'n': run.sources.length}) : tr('{n} checked', {'n': done}),
            onBack: () => Navigator.of(context).maybePop(),
            actions: [
              run.running
                  ? BarAction(Icons.stop_circle_outlined, tr('Stop'), run.stop)
                  : BarAction(Icons.refresh, tr('Check again'), () => run.start()),
              BarAction(Icons.copy, tr('Copy results'), () async {
                await Clipboard.setData(ClipboardData(text: await run.text()));
                if (context.mounted) toast(context, tr('Copied'));
              }),
              BarAction(Icons.save_alt, tr('Save results'), _save),
            ],
            body: ListView(
              padding: withBarRoom(context, EdgeInsets.all(desk ? 28 : 16)),
              children: [
                if (run.sources.isEmpty) Section(children: [FieldRow(title: tr('No extensions installed'), control: SizedBox())]),
                for (final s in run.sources) _source(s, run.results[s.id]),
              ],
            ),
          );
        },
      );

  Widget _source(ExtensionSource s, Checkup? c) {
    final support = supportOf(s.ext.manifest);
    return Section(
      title: '${s.name} ${s.ext.manifest['version'] ?? ''}',
      trailing: c == null ? null : _Mark(c.done ? c.status : null),
      children: [
        if (c == null) FieldRow(title: tr('Waiting'), small: true, control: SizedBox()),
        for (final st in c?.steps ?? const <CheckStep>[])
          FieldRow(
            leading: _Mark(st.status),
            title: st.name,
            help: [if (st.detail.isNotEmpty) st.detail, if (st.status != CheckStatus.skipped) '${st.took.inMilliseconds} ms'].join(' · '),
            small: true,
            control: const SizedBox(),
          ),
        if (c != null && c.done && c.status == CheckStatus.blocked && c.needsSignIn)
          FieldRow(title: tr('Sign in on the extension\'s page to check it'), small: true, control: SizedBox()),
        if (c != null && c.done && c.status == CheckStatus.blocked && !c.needsSignIn)
          FieldRow(
            title: tr('The site wants its browser check passed'),
            small: true,
            control: openCheckButton(s.id, () => run.start(only: [s.id])),
          ),
        if (c != null && c.done && (c.status == CheckStatus.fail || c.status == CheckStatus.warn) && support != null)
          FieldRow(
            title: tr('Tell the author'),
            small: true,
            control: OutlinedButton(onPressed: () => _report(s, c), child: Text(tr('Report a problem'))),
          ),
      ],
    );
  }
}

class _Mark extends StatelessWidget {
  final CheckStatus? status;
  const _Mark(this.status);
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final (icon, color, label) = switch (status) {
      null => (Icons.hourglass_empty, cs.outline, tr('Running')),
      CheckStatus.pass => (Icons.check_circle_outline, StatusColors.ok(context), tr('Passed')),
      CheckStatus.warn => (Icons.warning_amber_rounded, StatusColors.warn(context), tr('Passed with remarks')),
      CheckStatus.fail => (Icons.error_outline, cs.error, tr('Failed')),
      CheckStatus.blocked => (Icons.shield_outlined, cs.outline, tr('Blocked by a browser check')),
      CheckStatus.skipped => (Icons.remove, cs.outline, tr('Skipped')),
    };
    return Tooltip(message: label, child: Icon(icon, color: color, size: 22));
  }
}

/// `checkup-request.json` in the folder Hon looks in for automated runs: every installed
/// extension, or the `.js`/`.honx` files it lists beside it (tried without installing them).
/// Writes `checkup-report.json` and `.txt` there, then removes the request.
Future<void> runCheckupRequest(Directory dir) async {
  final req = File('${dir.path}/checkup-request.json');
  if (_requested || !await req.exists()) return;
  _requested = true;
  try {
    await _runRequest(dir, req);
  } finally {
    _requested = false;
  }
}

bool _requested = false;

/// Android: the app's folder under Android/data, which adb can write to. Elsewhere: beside
/// settings.json.
Future<Directory?> checkupDir() async =>
    Platform.isAndroid ? await getExternalStorageDirectory() : app.settings.file?.parent;

Future<void> _runRequest(Directory dir, File req) async {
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
  final rec = files.isEmpty ? null : _Recording.from(record, problems);
  final ext = app.extensions, check = ext.browserCheck, browse = ext.browserRun;
  if (rec != null) {
    ext
      ..trustedCertificates = rec.ca
      ..proxyOverride = rec.proxy;
    if (check != null) {
      ext.browserCheck = (name, url, cookies, {required show}) async {
        final got = await check(name, url, cookies, show: show);
        if (got != null) await rec.tell('check', {'host': url.host, 'cookies': got.cookies, 'userAgent': got.userAgent});
        return got;
      };
    }
    if (browse != null) {
      ext.browserRun = (r, cookie) async {
        final got = await browse(r, cookie);
        await rec.tell('run', {'url': '${r.url}', 'expression': r.expression, 'result': got});
        return got;
      };
    }
  }
  try {
    // A recording proxy tells one extension's answers from another's by when they came: one at a time.
    final jobs = rec != null ? 1 : (body is Map && body['jobs'] is int ? body['jobs'] as int : 4);
    await _runFiles(dir, files, problems, rec, jobs: jobs, quick: body is Map && body['quick'] == true);
  } finally {
    ext
      ..trustedCertificates = null
      ..proxyOverride = null
      ..browserCheck = check
      ..browserRun = browse;
    rec?.close();
  }
}

Future<void> _runFiles(Directory dir, List<String> files, List<String> problems, _Recording? rec,
    {required int jobs, required bool quick}) async {
  final trials = <ExtensionSource>[];
  for (final f in files) {
    try {
      trials.add(await app.extensions.trial(await File('${dir.path}/$f').readAsBytes()));
    } catch (e) {
      problems.add('$f: $e');
    }
  }
  late final CheckupRun run;
  // The report so far goes beside the request after each extension, under another name: a run
  // cut off still leaves what it checked, and the finished report's name says it is done.
  Future<void> write(String name) async {
    final json = await run.json()..['problems'] = problems;
    if (rec != null) json['recordedThrough'] = rec.proxy;
    await writeReport(dir, name, const JsonEncoder.withIndent(' ').convert(json), [await run.text(), ...problems].join('\n'));
  }

  run = CheckupRun(files.isEmpty ? [for (final s in app.sources.values) if (s is ExtensionSource) s] : trials,
      jobs: jobs,
      quick: quick,
      fetch: rec?.fetch,
      before: rec == null ? null : (s, seed) => rec.tell('start', {'id': s.id, 'version': '${s.ext.manifest['version'] ?? ''}', 'seed': seed}),
      after: () => write('checkup-partial'));
  try {
    await run.start();
    await write('checkup-report');
    for (final f in [File('${dir.path}/checkup-partial.json'), File('${dir.path}/checkup-partial.txt')]) {
      if (await f.exists()) await f.delete();
    }
  } finally {
    for (final t in trials) {
      await app.extensions.endTrial(t);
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
  final Transport _http;
  _Recording(this.proxy, this.ca) : _http = DartTransport(proxy: proxy, trustedCertificates: ca);

  /// Only a proxy on this device: the CA lets it read everything the extensions send.
  static _Recording? from(Object? r, List<String> problems) {
    if (r is! Map) return null;
    final proxy = '${r['proxy'] ?? ''}', ca = '${r['ca'] ?? ''}';
    if (!RegExp(r'^(127\.0\.0\.1|localhost):\d{1,5}$').hasMatch(proxy) || !ca.contains('BEGIN CERTIFICATE')) {
      problems.add(tr('record: needs a proxy on 127.0.0.1 and its CA; checked without recording'));
      return null;
    }
    try {
      return _Recording(proxy, utf8.encode(ca));
    } on TlsException catch (e) {
      problems.add('record: ${e.message}; checked without recording');
      return null;
    }
  }

  Future<void> tell(String what, Map<String, Object?> data) async {
    try {
      final res = await _http.send('POST', Uri.parse('http://hon-tape.invalid/$what'), {'content-type': 'application/json'},
          utf8.encode(jsonEncode(data)), app.net.timeout);
      await res.drain();
    } catch (_) {
      // A recording that misses something only replays worse; the checkup itself goes on.
    }
  }

  Future<Uint8List> fetch(ExtensionSource s, Uri u) async {
    final net = app.net;
    final (_, res) = await sendFollowing(
        _http, 'GET', u, (u) => {if (net.userAgent.isNotEmpty) 'user-agent': net.userAgent, ...net.authHeaders(u)},
        timeout: net.timeout, allowInsecure: true);
    final bytes = await res.readAll(net.maxBytes, stall: net.timeout);
    if (res.status >= 400 || bytes.isEmpty) throw Exception('HTTP ${res.status} for $u');
    return s.fixPage(u, bytes);
  }

  void close() => _http.close();
}
