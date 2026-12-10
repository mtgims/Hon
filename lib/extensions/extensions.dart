import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/secrets.dart';
import '../core/cronet.dart';
import '../core/settings.dart';
import '../core/store.dart';
import '../sources/source.dart';
import 'extension_source.dart';
import 'protocol.dart';
import '../core/l10n.dart';
import '../core/telemetry.dart';

/// With the keys pinned when it was added (empty: unsigned).
class TrustedRepo {
  final String url, name;
  List<String> keys;
  TrustedRepo(this.url, this.name, this.keys);

  Map<String, Object?> toJson() => {'url': url, 'name': name, 'keys': keys};
  static TrustedRepo fromJson(Map j) =>
      TrustedRepo('${j['url']}', '${j['name'] ?? j['url']}', [for (final k in (j['keys'] as List?) ?? const []) '$k']);
}

class Installed {
  final String id;
  String version, sha256;
  Map<String, Object?> manifest;

  /// Null when loaded from a file or in development.
  String? repo;

  /// Where development code is reloaded from.
  String? dev;
  Map<String, Object?> settings;

  /// The user's text added to every search on this site.
  String append;

  /// The user's defaults for the search filters.
  Map<String, Object?> filters;

  /// Browser checks by host: when the last one passed, and how long the previous pass lasted
  /// (epoch ms, ms).
  Map<String, ({int? passed, int? lasted})> checks;
  Installed(this.id, this.version, this.sha256, this.manifest,
      {this.repo, this.dev, Map<String, Object?>? settings, this.append = '', Map<String, Object?>? filters, Map<String, ({int? passed, int? lasted})>? checks})
      : settings = settings ?? {},
        filters = filters ?? {},
        checks = checks ?? {};

  Map<String, Object?> toJson() => {
        'id': id,
        'version': version,
        'sha256': sha256,
        'manifest': manifest,
        'repo': ?repo,
        'dev': ?dev,
        if (settings.isNotEmpty) 'settings': settings,
        if (append.isNotEmpty) 'append': append,
        if (filters.isNotEmpty) 'filters': filters,
        if (checks.isNotEmpty) 'checks': {for (final e in checks.entries) e.key: {'passed': ?e.value.passed, 'lasted': ?e.value.lasted}},
      };

  static Installed? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['manifest'] is! Map) return null;
    return Installed(j['id'] as String, '${j['version']}', '${j['sha256']}', (j['manifest'] as Map).cast(),
        repo: j['repo'] as String?,
        dev: j['dev'] as String?,
        settings: (j['settings'] as Map?)?.cast(),
        append: j['append'] as String? ?? '',
        filters: (j['filters'] as Map?)?.cast(),
        checks: {
          for (final e in ((j['checks'] as Map?) ?? const {}).entries)
            if (e.value is Map) '${e.key}': (passed: (e.value as Map)['passed'] as int?, lasted: (e.value as Map)['lasted'] as int?),
        });
  }
}

/// [repo]: the repo it comes from, which it counts as from once updated.
typedef ExtensionUpdate = ({Installed installed, RepoEntry entry, String repo});

/// Each runs as an [ExtensionSource] in `app.sources`, stored as `<dir>/<id>.js`, or `<id>.honx`
/// for packages with files. Sign-ins and password settings live in [Secrets]
/// (`ext.<id>.cookies`, `ext.<id>.secret.<key>`), never in files.
class Extensions extends ChangeNotifier {
  final Directory dir;
  final Secrets secrets;
  final Settings settings;
  final Map<String, Source> sources;
  final JsonFile file;
  final ExtensionStorage storage;
  final RepoClient Function(NetConfig net) repoClient;
  final cache = ExtensionCache();
  final repos = <TrustedRepo>[];
  final installed = <String, Installed>{};

  /// Why an installed extension isn't running, by id.
  final errors = <String, String>{};
  final _saveCookies = <String, Timer>{};
  final _watches = <String, StreamSubscription<Uint8List>>{};

  /// Out of sight first, then on screen if it needs a person, or right away with [show]. Null
  /// where the device has no web view.
  Future<BrowserCheckPass?> Function(String name, Uri url, List<String> cookies, {required bool show})? browserCheck;

  /// Extensions whose next check opens on screen (the user pressed Open after one failed out of
  /// sight), until when.
  final _showCheck = <String, DateTime>{};

  /// Sites keep a pass for a while; this records when.
  void checkPassed(String id, String host) {
    final i = installed[id];
    if (i == null) return;
    i.checks[host] = (passed: DateTime.now().millisecondsSinceEpoch, lasted: i.checks[host]?.lasted);
    _save();
    notifyListeners();
  }

  /// Asked for a check again, so the last pass lasted until now.
  void _checkNeeded(String id, String host) {
    final i = installed[id], was = i?.checks[host];
    if (i == null || was?.passed == null) return;
    i.checks[host] = (passed: null, lasted: DateTime.now().millisecondsSinceEpoch - was!.passed!);
    _save();
  }

  /// If it comes within a minute.
  void showNextCheck(String id) => _showCheck[id] = DateTime.now().add(const Duration(minutes: 1));

  /// Hidden page for `host.browser.run`, with `cookie` being what the extension's jar sends there
  /// (a passed check, say). Null where the device has no web view.
  Future<String?> Function(BrowserRun run, String cookie)? browserRun;

  Extensions(this.dir, this.secrets, this.settings, this.sources,
      {required this.file, required this.storage, RepoClient Function(NetConfig)? repoClient})
      : repoClient = repoClient ?? ((net) => RepoClient(net: net));

  Iterable<ExtensionSource> get running => sources.values.whereType<ExtensionSource>();

  /// Extra CAs (PEM) extensions trust, and a proxy that wins over Settings › Network. Tests and
  /// recorded checkups set them to record and replay sites through a local proxy.
  List<int>? trustedCertificates;
  String? proxyOverride;

  /// Off only for replayed checkups, which reach no site.
  bool rateLimited = true;

  NetConfig get net {
    final proxy = settings.s('net.proxy').trim();
    return NetConfig(
        userAgent: settings.agentFor('ext.ua'),
        proxy: proxyOverride ?? (proxy.isEmpty ? null : proxy),
        trustedCertificates: trustedCertificates,
        rateLimited: rateLimited,
        platform: platformTransport(settings.b('net.cronet')));
  }

  File _file(String id, {required bool packed}) => File(p.join(dir.path, '$id.${packed ? 'honx' : 'js'}'));

  Future<Uint8List> _read(String id) async {
    final honx = _file(id, packed: true);
    return (await honx.exists() ? honx : _file(id, packed: false)).readAsBytes();
  }

  Future<void> load() async {
    final j = await file.read();
    if (j is Map) {
      for (final r in (j['repos'] as List?) ?? const []) {
        if (r is Map) repos.add(TrustedRepo.fromJson(r));
      }
      for (final e in (j['installed'] as List?) ?? const []) {
        final i = Installed.fromJson(e);
        if (i != null) installed[i.id] = i;
      }
      lastChecked = DateTime.tryParse('${j['checked'] ?? ''}');
    }
    for (final i in installed.values) {
      await _activate(i);
      if (i.dev != null) _watch(i.id, i.dev!);
    }
    notifyListeners();
  }

  void _save() => file.schedule(() => {
        'repos': [for (final r in repos) r.toJson()],
        'installed': [for (final i in installed.values) i.toJson()],
        'checked': ?lastChecked?.toIso8601String(),
      });

  Future<void> _activate(Installed i, [ExtensionPackage? package]) async {
    final old = sources.remove(i.id);
    if (old is ExtensionSource) await old.ext.dispose();
    errors.remove(i.id);
    try {
      package ??= ExtensionPackage.fromBytes(await _read(i.id));
    } on FileSystemException {
      errors[i.id] = tr('Its file is missing; install it again');
      return;
    } on ExtensionException catch (e) {
      errors[i.id] = e.message;
      return;
    }
    sources[i.id] = ExtensionSource(_build(i.id, i.manifest, package, i.settings))
      ..append = i.append
      ..defaultFilters = i.filters;
  }

  /// [package] as a source wired like an installed one (network, cookies, checks, the user's
  /// settings for it), without installing it. [persist] off keeps cookies and storage in memory.
  Extension _build(String id, Map<String, Object?> manifest, ExtensionPackage package, Map<String, Object?> values,
      {bool persist = true}) {
    final name = manifest['name'] as String? ?? id;
    return Extension(
      code: package.code,
      files: package.files,
      manifest: manifest,
      cache: cache,
      storage: persist ? storage : MemoryStorage(),
      settings: values,
      secrets: {
        for (final k in Extension.secretKeysOf(manifest))
          if (secrets['ext.$id.secret.$k'].isNotEmpty) k: secrets['ext.$id.secret.$k'],
      },
      cookies: _cookies(id),
      net: net,
      onCookies: persist ? (jar) => _keepCookies(id, jar) : null,
      agents: _agents(id),
      onAgents: persist ? (a) => unawaited(secrets.set('ext.$id.agents', a.isEmpty ? '' : jsonEncode(a))) : null,
      onBrowserCheck: (url, cookies) async {
        if (!settings.b('ext.browserCheck')) {
          throw StateError('${tr('{host} asks to check the browser first', {'host': url.host})}${cookies.isEmpty ? ' (Cloudflare)' : ''}. '
              '${tr('Turn on Settings › Network › Pass browser checks, or paste the cookies from your browser')}');
        }
        final pass = browserCheck;
        if (pass == null) {
          throw StateError('${tr('{host} asks to check the browser first', {'host': url.host})}${cookies.isEmpty ? ' (Cloudflare)' : ''}. '
              '${tr("This device has no browser Hon can show. Open the site in your browser and paste its cookies on the extension's page")}');
        }
        final asked = _showCheck.remove(id);
        _checkNeeded(id, url.host);
        final got = await pass(name, url, cookies, show: asked != null && asked.isAfter(DateTime.now()));
        if (got != null) checkPassed(id, url.host);
        return got;
      },
      onBrowserRun: (r) async {
        final run = browserRun;
        if (run == null) {
          throw StateError(tr('{host} needs a web page to run in, and Hon has none on this device', {'host': r.url.host}));
        }
        final src = sources[id];
        return run(r, src is ExtensionSource ? src.ext.cookieHeader(r.url) : '');
      },
      onLog: kDebugMode ? (line) => debugPrint('[$id] $line') : null,
    );
  }

  /// A `.js` or `.honx` to try out (a checkup of code not released yet): with the installed
  /// copy's settings and cookies when there is one, nothing saved. Dispose its `ext` after.
  Future<ExtensionSource> trial(Uint8List bytes) async {
    final package = ExtensionPackage.fromBytes(bytes);
    final manifest = checkHonManifest(await package.readManifest());
    final id = manifest['id'] as String;
    final i = installed[id];
    final s = ExtensionSource(_build(id, manifest, package, i?.settings ?? const {}, persist: false))
      ..append = i?.append ?? ''
      ..defaultFilters = i?.filters ?? const {};
    // Until [endTrial], images load with its headers instead of the installed copy's.
    _trials[id] = s;
    return s;
  }

  Future<void> endTrial(ExtensionSource s) async {
    if (_trials[s.id] == s) _trials.remove(s.id);
    await s.ext.dispose();
  }

  final _trials = <String, ExtensionSource>{};

  Map<String, String> _agents(String id) {
    final raw = secrets['ext.$id.agents'];
    if (raw.isEmpty) return const {};
    try {
      return (jsonDecode(raw) as Map).cast<String, String>();
    } catch (_) {
      return const {};
    }
  }

  List<Map<String, Object?>> _cookies(String id) {
    final raw = secrets['ext.$id.cookies'];
    if (raw.isEmpty) return const [];
    try {
      return [for (final c in jsonDecode(raw) as List) (c as Map).cast()];
    } catch (_) {
      return const [];
    }
  }

  // The jar changes on many responses; write the keyring at most every couple of seconds.
  void _keepCookies(String id, List<Map<String, Object?>> jar) {
    _saveCookies[id]?.cancel();
    _saveCookies[id] = Timer(const Duration(seconds: 2), () {
      _saveCookies.remove(id);
      unawaited(secrets.set('ext.$id.cookies', jar.isEmpty ? '' : jsonEncode(jar)));
    });
    // A sign-in or out shows at once; other cookie changes at most twice a second: with a
    // hundred sources searching, rebuilding every page that shows extensions on each response
    // took most of the UI thread.
    final signedIn = sources[id]?.signedIn ?? false;
    if (_signedIn[id] != signedIn) {
      _signedIn[id] = signedIn;
      _cookiesChanged?.cancel();
      _cookiesChanged = null;
      notifyListeners();
      return;
    }
    _cookiesChanged ??= Timer(const Duration(milliseconds: 500), () {
      _cookiesChanged = null;
      notifyListeners();
    });
  }

  Timer? _cookiesChanged;
  final _signedIn = <String, bool>{};

  Future<void> flush() async {
    for (final id in [..._saveCookies.keys]) {
      _saveCookies.remove(id)?.cancel();
      final src = sources[id];
      if (src is ExtensionSource) {
        final jar = src.ext.cookies;
        await secrets.set('ext.$id.cookies', jar.isEmpty ? '' : jsonEncode(jar));
      }
    }
    if (storage is FileStorage) await (storage as FileStorage).flush();
    await file.flush();
  }

  /// For the user to look at before adding. A repo already added is checked against its pinned keys.
  Future<Repo> preview(String url) async {
    final known = repos.where((r) => r.url == RepoClient.indexUri(url).toString()).firstOrNull;
    return repoClient(net).fetch(url, pinned: known?.keys);
  }

  void addRepo(Repo repo) {
    final url = repo.url.toString();
    repos.removeWhere((r) => r.url == url);
    repos.add(TrustedRepo(url, repo.name, repo.keys));
    _save();
    notifyListeners();
  }

  void removeRepo(String url) {
    repos.removeWhere((r) => r.url == url);
    _save();
    notifyListeners();
  }

  Future<void> install(RepoEntry entry, Repo repo) async {
    await Telemetry.span('install', () async {
      final d = await repoClient(net).download(entry);
      await _install(d.bytes, repo: repo.url.toString());
    }, {'src': entry.id});
  }

  /// `.js` or `.honx`.
  Future<String> installFile(Uint8List bytes) => _install(bytes);

  Future<String> installCode(String code) => _install(utf8.encode(code));

  Future<String> _install(Uint8List bytes, {String? repo, String? dev}) async {
    final package = ExtensionPackage.fromBytes(bytes);
    final manifest = checkHonManifest(await package.readManifest());
    final id = manifest['id'] as String;
    await dir.create(recursive: true);
    final file = _file(id, packed: package.packed), other = _file(id, packed: !package.packed);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(file.path);
    if (await other.exists()) await other.delete();
    final old = installed[id];
    final i = installed[id] = Installed(id, manifest['version'] as String, sha256.convert(bytes).toString(), manifest,
        repo: repo, dev: dev, settings: old?.settings, append: old?.append ?? '', filters: old?.filters);
    _save();
    await _activate(i, package);
    notifyListeners();
    return id;
  }

  /// Along with its sign-in, password settings and stored data.
  Future<void> uninstall(String id) async {
    stopDev(id);
    final src = sources.remove(id);
    if (src is ExtensionSource) await src.ext.dispose();
    final i = installed.remove(id);
    errors.remove(id);
    _saveCookies.remove(id)?.cancel();
    await secrets.set('ext.$id.cookies', '');
    await secrets.set('ext.$id.agents', '');
    for (final k in i == null ? const <String>[] : Extension.secretKeysOf(i.manifest)) {
      await secrets.set('ext.$id.secret.$k', '');
    }
    await storage.write(id, const {});
    for (final f in [_file(id, packed: true), _file(id, packed: false)]) {
      try {
        await f.delete();
      } on FileSystemException {
        // Already gone.
      }
    }
    _save();
    notifyListeners();
  }

  /// Newest versions only. Repos that fail are skipped and listed in [failed]. An extension
  /// installed from a file is updated from a repo that has it; one from a repo, from that repo
  /// while it's added, else from another that has it.
  Future<List<ExtensionUpdate>> updates({Map<String, String>? failed}) async {
    final best = <String, ExtensionUpdate>{};
    for (final r in [...repos]) {
      final Repo repo;
      try {
        repo = await repoClient(net).fetch(r.url, pinned: r.keys);
      } on RepoException catch (e) {
        failed?[r.name] = e.message;
        continue;
      }
      if (repo.keys.isNotEmpty && !listEquals(repo.keys, r.keys)) {
        // A new key list signed by a pinned key is how a repo changes keys.
        r.keys = repo.keys;
        _save();
      }
      for (final e in repo.extensions) {
        final i = installed[e.id];
        if (i == null || i.dev != null || compareVersions(e.version, i.version) <= 0) continue;
        final own = i.repo != null && repos.any((x) => x.url == i.repo);
        if (own && i.repo != r.url) continue;
        final had = best[e.id];
        if (had == null || compareVersions(e.version, had.entry.version) > 0) best[e.id] = (installed: i, entry: e, repo: r.url);
      }
    }
    return best.values.toList();
  }

  Future<void> update(ExtensionUpdate u) async {
    final d = await repoClient(net).download(u.entry);
    await _install(d.bytes, repo: u.repo);
    available.removeWhere((x) => x.installed.id == u.installed.id);
    notifyListeners();
  }

  /// From the last check, still newer than what's installed.
  List<ExtensionUpdate> available = [];
  List<ExtensionUpdate> get pending => [
        for (final u in available)
          if (installed[u.installed.id] case final i? when i.dev == null && compareVersions(u.entry.version, i.version) > 0) u,
      ];
  DateTime? lastChecked;
  bool checking = false;

  /// Repo by name → why the last check couldn't read it.
  Map<String, String> checkFailed = {};

  /// Extension name → why its automatic update failed.
  Map<String, String> updateFailed = {};

  /// Names of the extensions the last automatic update installed, for the notice.
  List<String> justUpdated = [];

  String get updateMode => settings.s('ext.updates');

  /// After start, on coming back to Hon, on opening Extensions: checks when the last check is
  /// older than [every].
  Future<void> checkIfDue({Duration every = const Duration(hours: 6)}) async {
    if (updateMode == 'off' || repos.isEmpty || checking) return;
    final last = lastChecked, now = DateTime.now();
    if (last != null && now.difference(last) < every && !last.isAfter(now)) return;
    await checkUpdates();
  }

  /// With 'auto', installs what it finds.
  Future<void> checkUpdates({bool manual = false}) async {
    if (checking) return;
    checking = true;
    notifyListeners();
    final failed = <String, String>{};
    try {
      available = await updates(failed: failed);
      checkFailed = failed;
      lastChecked = DateTime.now();
      _save();
    } finally {
      checking = false;
      notifyListeners();
    }
    if (updateMode == 'auto' && !manual) await updateAll(auto: true);
  }

  Future<void> updateAll({bool auto = false}) async {
    final done = <String>[], failed = <String, String>{};
    for (final u in pending) {
      final name = '${u.entry.name.isEmpty ? u.installed.manifest['name'] ?? u.installed.id : u.entry.name}';
      try {
        await update(u);
        done.add(name);
      } on RepoException catch (e) {
        failed[name] = e.message;
      } on ExtensionException catch (e) {
        failed[name] = e.message;
      } on ArgumentError catch (e) {
        failed[name] = '${e.message}';
      }
    }
    updateFailed = failed;
    if (auto) justUpdated = done;
    notifyListeners();
  }

  void setSettings(String id, Map<String, Object?> values) {
    final i = installed[id];
    if (i == null) return;
    final secret = Extension.secretKeysOf(i.manifest).toSet();
    i.settings = {for (final e in values.entries) if (!secret.contains(e.key)) e.key: e.value};
    final src = sources[id];
    if (src is ExtensionSource) src.ext.settings = i.settings;
    _save();
    notifyListeners();
  }

  void setAppend(String id, String text) {
    final i = installed[id];
    if (i == null) return;
    i.append = text.trim();
    final src = sources[id];
    if (src is ExtensionSource) src.append = i.append;
    _save();
    notifyListeners();
  }

  /// Null goes back to the extension's default.
  void setDefaultFilter(String id, String key, Object? value) {
    final i = installed[id];
    if (i == null) return;
    i.filters = {...i.filters, key: value}..removeWhere((_, v) => v == null);
    final src = sources[id];
    if (src != null) src.defaultFilters = i.filters;
    _save();
    notifyListeners();
  }

  void resetDefaultFilters(String id) {
    final i = installed[id];
    if (i == null) return;
    i.filters = {};
    sources[id]?.defaultFilters = i.filters;
    _save();
    notifyListeners();
  }

  Future<void> setSecret(String id, String key, String value) async {
    await secrets.set('ext.$id.secret.$key', value);
    final src = sources[id];
    if (src is ExtensionSource) src.ext.secrets = {...src.ext.secrets, key: value.trim()}..removeWhere((_, v) => v.isEmpty);
    notifyListeners();
  }

  bool hasSecret(String id, String key) => secrets['ext.$id.secret.$key'].isNotEmpty;

  /// From a file, a package folder, or a URL on this device or the LAN, reloading on every change
  /// until [stopDev].
  Future<String> loadDev(String source) async {
    final code = await watchExtension(source).first;
    final id = await _install(code, dev: source);
    _watch(id, source);
    return id;
  }

  void _watch(String id, String source) {
    unawaited(_watches.remove(id)?.cancel());
    var first = true;
    _watches[id] = watchExtension(source).listen((code) async {
      if (first) {
        first = false;
        if (sha256.convert(code).toString() == installed[id]?.sha256) return;
      }
      try {
        await _install(code, dev: source);
      } on ExtensionException catch (e) {
        errors[id] = e.message;
        notifyListeners();
      }
    }, onError: (Object e) {
      errors[id] = tr('Could not reload from {path}: {error}', {'path': source, 'error': e});
      notifyListeners();
    });
  }

  void stopDev(String id) {
    unawaited(_watches.remove(id)?.cancel());
    final i = installed[id];
    if (i?.dev == null) return;
    i!.dev = null;
    _save();
    notifyListeners();
  }

  /// Extensions restart with new network settings on their next call.
  Future<void> reconfigure() async {
    for (final i in installed.values) {
      if (sources[i.id] is ExtensionSource) await _activate(i);
    }
  }

  /// For requests the app makes itself: each extension's image headers and cookies.
  Map<String, String> headersFor(Uri u) {
    final out = <String, String>{};
    for (final s in {for (final s in running) s.id: s, ..._trials}.values) {
      for (final e in s.headersFor(u).entries) {
        out[e.key] = e.key == 'cookie' && out['cookie'] != null ? '${out['cookie']}; ${e.value}' : e.value;
      }
    }
    return out;
  }

  @override
  void dispose() {
    for (final w in _watches.values) {
      unawaited(w.cancel());
    }
    for (final s in running) {
      unawaited(s.ext.dispose());
    }
    super.dispose();
  }
}
