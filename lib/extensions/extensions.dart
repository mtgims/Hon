import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/secrets.dart';
import '../core/settings.dart';
import '../core/store.dart';
import '../sources/source.dart';
import 'extension_source.dart';
import 'protocol.dart';

/// A repo the user added, with the keys pinned then (empty: unsigned).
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

  /// The repo it came from; null when loaded from a file or in development.
  String? repo;

  /// Where the code is reloaded from while developing it.
  String? dev;
  Map<String, Object?> settings;

  /// Text added to every search on this site (the user's, not the extension's).
  String append;

  /// The user's defaults for the extension's search filters.
  Map<String, Object?> filters;

  /// Browser checks by host: when the last one passed, and how long the one before lasted
  /// (from its pass to the next check there), in ms since 1970 and ms.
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

/// An update a repo offers for an installed extension.
typedef ExtensionUpdate = ({Installed installed, RepoEntry entry});

/// Installed extensions and the repos they come from. Each one runs as an [ExtensionSource]
/// in the app's `sources`. Each lives in `<dir>/<id>.js`, or `<id>.honx` when it is a package
/// with files of its own; its sign-ins and password settings
/// live in [Secrets] (`ext.<id>.cookies`, `ext.<id>.secret.<key>`), never in files.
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

  /// Passes a site's browser check (Cloudflare's "Just a moment…", or the site's own that sets
  /// one of `cookies`): out of sight first, then on screen if it needs a person, unless
  /// [show], when the user asked for the page. Null where this device has no web view.
  Future<BrowserCheckPass?> Function(String name, Uri url, List<String> cookies, {required bool show})? browserCheck;

  /// Extensions whose next browser check opens on screen, until when: the user pressed Open
  /// on one that failed out of sight.
  final _showCheck = <String, DateTime>{};

  /// A browser check of extension [id] passed for [host] (a site keeps it for a while).
  void checkPassed(String id, String host) {
    final i = installed[id];
    if (i == null) return;
    i.checks[host] = (passed: DateTime.now().millisecondsSinceEpoch, lasted: i.checks[host]?.lasted);
    _save();
    notifyListeners();
  }

  /// [host] asks extension [id] for a check again: the last pass there lasted until now.
  void _checkNeeded(String id, String host) {
    final i = installed[id], was = i?.checks[host];
    if (i == null || was?.passed == null) return;
    i.checks[host] = (passed: null, lasted: DateTime.now().millisecondsSinceEpoch - was!.passed!);
    _save();
  }

  /// The next browser check of extension [id] opens on screen, if it comes within a minute.
  void showNextCheck(String id) => _showCheck[id] = DateTime.now().add(const Duration(minutes: 1));

  /// Opens a page the user doesn't see for `host.browser.run`, with `cookie`: what the
  /// extension's jar sends to that address, such as a passed browser check. Null where this
  /// device has no web view.
  Future<String?> Function(BrowserRun run, String cookie)? browserRun;

  Extensions(this.dir, this.secrets, this.settings, this.sources,
      {required this.file, required this.storage, RepoClient Function(NetConfig)? repoClient})
      : repoClient = repoClient ?? ((net) => RepoClient(net: net));

  Iterable<ExtensionSource> get running => sources.values.whereType<ExtensionSource>();

  NetConfig get net {
    final ua = settings.s('ext.ua').trim(), proxy = settings.s('net.proxy').trim();
    return ua.isEmpty ? NetConfig(proxy: proxy.isEmpty ? null : proxy) : NetConfig(userAgent: ua, proxy: proxy.isEmpty ? null : proxy);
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
      });

  Future<void> _activate(Installed i, [ExtensionPackage? package]) async {
    final old = sources.remove(i.id);
    if (old is ExtensionSource) await old.ext.dispose();
    errors.remove(i.id);
    try {
      package ??= ExtensionPackage.fromBytes(await _read(i.id));
    } on FileSystemException {
      errors[i.id] = 'Its file is missing; install it again';
      return;
    } on ExtensionException catch (e) {
      errors[i.id] = e.message;
      return;
    }
    final id = i.id;
    final ext = Extension(
      code: package.code,
      files: package.files,
      manifest: i.manifest,
      cache: cache,
      storage: storage,
      settings: i.settings,
      secrets: {
        for (final k in Extension.secretKeysOf(i.manifest))
          if (secrets['ext.$id.secret.$k'].isNotEmpty) k: secrets['ext.$id.secret.$k'],
      },
      cookies: _cookies(id),
      net: net,
      onCookies: (jar) => _keepCookies(id, jar),
      agents: _agents(id),
      onAgents: (a) => unawaited(secrets.set('ext.$id.agents', a.isEmpty ? '' : jsonEncode(a))),
      onBrowserCheck: (url, cookies) async {
        if (!settings.b('ext.browserCheck')) {
          throw StateError('${url.host} asks to check the browser first${cookies.isEmpty ? ' (Cloudflare)' : ''}. '
              'Turn on Settings › Network › Pass browser checks, or paste the cookies from your browser');
        }
        final pass = browserCheck;
        if (pass == null) {
          throw StateError('${url.host} asks to check the browser first${cookies.isEmpty ? ' (Cloudflare)' : ''}, and this device has no browser Hon can show. '
              'Open the site in your browser and paste its cookies on the extension\'s page');
        }
        final asked = _showCheck.remove(id);
        _checkNeeded(id, url.host);
        final got = await pass(i.manifest['name'] as String? ?? id, url, cookies, show: asked != null && asked.isAfter(DateTime.now()));
        if (got != null) checkPassed(id, url.host);
        return got;
      },
      onBrowserRun: (r) async {
        final run = browserRun;
        if (run == null) {
          throw StateError('${r.url.host} needs a web page to run in, and Hon has none on this device');
        }
        final src = sources[id];
        return run(r, src is ExtensionSource ? src.ext.cookieHeader(r.url) : '');
      },
      onLog: kDebugMode ? (line) => debugPrint('[$id] $line') : null,
    );
    sources[id] = ExtensionSource(ext)
      ..append = i.append
      ..defaultFilters = i.filters;
  }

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

  // The jar changes with many responses; write the keyring at most every couple of seconds.
  void _keepCookies(String id, List<Map<String, Object?>> jar) {
    _saveCookies[id]?.cancel();
    _saveCookies[id] = Timer(const Duration(seconds: 2), () {
      _saveCookies.remove(id);
      unawaited(secrets.set('ext.$id.cookies', jar.isEmpty ? '' : jsonEncode(jar)));
    });
    notifyListeners();
  }

  /// Writes cookie changes that are still waiting.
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

  /// Reads a repo, for the user to look at before adding it. A repo already added is checked
  /// against its pinned keys.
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
    final d = await repoClient(net).download(entry);
    await _install(d.bytes, repo: repo.url.toString());
  }

  /// Installs an extension the user picked from a file (`.js` or `.honx`).
  Future<String> installFile(Uint8List bytes) => _install(bytes);

  /// Installs a plain extension from its code.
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

  /// Removes an extension with its sign-in, password settings and stored data.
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
        // already gone
      }
    }
    _save();
    notifyListeners();
  }

  /// Updates the repos offer, newest versions only. Repos that fail are skipped and reported
  /// in [failed].
  Future<List<ExtensionUpdate>> updates({Map<String, String>? failed}) async {
    final out = <ExtensionUpdate>[];
    for (final r in [...repos]) {
      final Repo repo;
      try {
        repo = await repoClient(net).fetch(r.url, pinned: r.keys);
      } on RepoException catch (e) {
        failed?[r.name] = e.message;
        continue;
      }
      if (repo.keys.isNotEmpty && !listEquals(repo.keys, r.keys)) {
        // The index, signed by a pinned key, lists new keys: that's how a repo changes keys.
        r.keys = repo.keys;
        _save();
      }
      for (final e in repo.extensions) {
        final i = installed[e.id];
        if (i != null && i.repo == r.url && i.dev == null && compareVersions(e.version, i.version) > 0) {
          out.add((installed: i, entry: e));
        }
      }
    }
    return out;
  }

  Future<void> update(ExtensionUpdate u) async {
    final d = await repoClient(net).download(u.entry);
    await _install(d.bytes, repo: u.installed.repo);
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

  /// Sets the user's default for one search filter; null goes back to the extension's.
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

  /// Loads an extension from [source] (a file, a package's folder, or a link served from this
  /// device or the local network) and reloads it whenever it changes, until [stopDev].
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
      errors[id] = 'Could not reload from $source: $e';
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

  /// Applies network settings: every extension restarts with them on its next call.
  Future<void> reconfigure() async {
    for (final i in installed.values) {
      if (sources[i.id] is ExtensionSource) await _activate(i);
    }
  }

  /// Headers for a request the app makes to [u]: each extension's image headers and cookies.
  Map<String, String> headersFor(Uri u) {
    final out = <String, String>{};
    for (final s in running) {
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
