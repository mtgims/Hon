import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/models.dart' show Gallery;
import '../core/secrets.dart';
import '../core/settings.dart';
import '../core/store.dart';
import '../sources/source.dart';
import 'extension_source.dart';
import 'protocol.dart';
import '../core/l10n.dart';
import '../core/net.dart' show PlatformClient, SiteGate, dartClient;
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

  /// The keys its repo was signed with when it came, so only an index one of them signs can
  /// update it, wherever that index is served. Empty from a file, or from an unsigned repo
  /// (which then updates only from that same repo while it's added).
  List<String> keys;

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

  /// A site on a theme: the theme's id, the config its repo (or the user) gave, and the user's
  /// own changes to it (a new address, say), which win over the repo's.
  String? theme;
  Map<String, Object?>? config;
  Map<String, Object?> overrides;

  /// The last check read every repo that could update it, and none lists it any more.
  bool unlisted;
  Installed(this.id, this.version, this.sha256, this.manifest,
      {this.repo,
      List<String>? keys,
      this.dev,
      Map<String, Object?>? settings,
      this.append = '',
      Map<String, Object?>? filters,
      Map<String, ({int? passed, int? lasted})>? checks,
      this.theme,
      this.config,
      Map<String, Object?>? overrides,
      this.unlisted = false})
      : keys = keys ?? [],
        settings = settings ?? {},
        filters = filters ?? {},
        checks = checks ?? {},
        overrides = overrides ?? {};

  /// What the theme is given: the config with the user's changes.
  Map<String, Object?> get siteConfig => {...?config, ...overrides};

  Map<String, Object?> toJson() => {
        'id': id,
        'version': version,
        'sha256': sha256,
        'manifest': manifest,
        'repo': ?repo,
        if (keys.isNotEmpty) 'keys': keys,
        'dev': ?dev,
        if (settings.isNotEmpty) 'settings': settings,
        if (append.isNotEmpty) 'append': append,
        if (filters.isNotEmpty) 'filters': filters,
        'theme': ?theme,
        'config': ?config,
        if (overrides.isNotEmpty) 'overrides': overrides,
        if (unlisted) 'unlisted': true,
      };

  Map<String, Object?> checksToJson() => {for (final e in checks.entries) e.key: {'passed': ?e.value.passed, 'lasted': ?e.value.lasted}};

  /// Hon before 1.5 kept them in extensions.json, under each extension.
  static Map<String, ({int? passed, int? lasted})> checksFromJson(Object? j) => {
        for (final e in ((j is Map ? j : null) ?? const {}).entries)
          if (e.value is Map) '${e.key}': (passed: (e.value as Map)['passed'] as int?, lasted: (e.value as Map)['lasted'] as int?),
      };

  static Installed? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['manifest'] is! Map) return null;
    return Installed(j['id'] as String, '${j['version']}', '${j['sha256']}', (j['manifest'] as Map).cast(),
        repo: j['repo'] as String?,
        keys: _strings(j['keys']),
        dev: j['dev'] as String?,
        settings: (j['settings'] as Map?)?.cast(),
        append: j['append'] as String? ?? '',
        filters: (j['filters'] as Map?)?.cast(),
        checks: checksFromJson(j['checks']),
        theme: j['theme'] as String?,
        config: (j['config'] as Map?)?.cast(),
        overrides: (j['overrides'] as Map?)?.cast(),
        unlisted: j['unlisted'] == true);
  }
}

/// Code shared by sites, stored once as `<dir>/themes/<id>.js`.
class InstalledTheme {
  final String id;
  String version, sha256;
  Map<String, Object?> manifest;

  /// The repo it came from, and the keys that signed it (see [Installed.keys]).
  String? repo;
  List<String> keys;
  InstalledTheme(this.id, this.version, this.sha256, this.manifest, {this.repo, List<String>? keys}) : keys = keys ?? [];

  String get name => '${manifest['name'] ?? id}';

  /// The theme's own fields for a site, beyond address, name and languages.
  List<Map<String, Object?>> get fields => [for (final f in (manifest['fields'] as List?) ?? const []) if (f is Map) f.cast()];

  Map<String, Object?> toJson() =>
      {'id': id, 'version': version, 'sha256': sha256, 'manifest': manifest, 'repo': ?repo, if (keys.isNotEmpty) 'keys': keys};

  static InstalledTheme? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['manifest'] is! Map) return null;
    return InstalledTheme(j['id'] as String, '${j['version']}', '${j['sha256']}', (j['manifest'] as Map).cast(),
        repo: j['repo'] as String?, keys: _strings(j['keys']));
  }
}

List<String> _strings(Object? j) => [for (final k in j is List ? j : const []) '$k'];

/// An install over an extension that came from somewhere else: another repo, a file, or a
/// different file. Its sign-in, cookies and stored data don't carry over to the new code.
class OtherSource implements Exception {
  final String id, name;
  OtherSource(this.id, this.name);

  @override
  String toString() => tr('{name} is installed from another source', {'name': name});
}

/// An update that would let [name] connect to [hosts] it couldn't reach before, or read sign-in
/// [cookies] that were hidden from it. Held until the user agrees; passing this back as
/// `approved` installs it as long as the update asks for no more than this.
class WiderReach implements Exception {
  final String id, name;
  final List<String> hosts, cookies;
  WiderReach(this.id, this.name, this.hosts, this.cookies);

  bool covers(WiderReach other) => other.hosts.every(hosts.contains) && other.cookies.every(cookies.contains);

  @override
  String toString() => hosts.isEmpty
      ? tr('{name} could read its sign-in cookies', {'name': name})
      : tr('{name} would also connect to {hosts}', {'name': name, 'hosts': hosts.join(', ')});
}

/// Asked when an update would reach further; true lets it.
typedef AskReach = Future<bool> Function(WiderReach wider);

/// A newer theme in a repo than the one installed.
typedef ThemeUpdate = ({InstalledTheme installed, RepoTheme theme, String repo});

/// [repo]: the repo it comes from, which it counts as from once updated.
typedef ExtensionUpdate = ({Installed installed, RepoEntry entry, String repo});

/// Each runs as an [ExtensionSource] in `app.sources`, stored as `<dir>/<id>.js`, or `<id>.honx`
/// for packages with files. Sign-ins and password settings live in [Secrets]
/// (`ext.<id>.cookies`, `ext.<id>.secret.<key>`), never in files.
class Extensions extends ChangeNotifier implements SiteGate {
  final Directory dir;
  final Secrets secrets;
  final Settings settings;
  final Map<String, Source> sources;
  final JsonFile file;

  /// When each site's browser check passed ([Installed.checks]), by extension. They change with
  /// every check, and [file], which holds every manifest, is too big to write that often.
  final JsonFile? checksFile;
  final ExtensionStorage storage;
  final RepoClient Function(NetConfig net) repoClient;
  final cache = ExtensionCache();
  final repos = <TrustedRepo>[];
  final installed = <String, Installed>{};
  final themes = <String, InstalledTheme>{};

  /// Why an installed extension isn't running, by id.
  final errors = <String, String>{};
  final _saveCookies = <String, Timer>{};
  final _watches = <String, StreamSubscription<Uint8List>>{};

  /// Out of sight first, then on screen if it needs a person, or right away with [show]; the
  /// time on screen goes through [onScreen]. Null where the device has no web view.
  Future<BrowserCheckPass?> Function(String name, Uri url, List<String> cookies, {required bool show, required OnScreen onScreen})? browserCheck;

  /// Extensions whose next check opens on screen (the user pressed Open after one failed out of
  /// sight), until when.
  final _showCheck = <String, DateTime>{};

  /// Sites keep a pass for a while; this records when.
  void checkPassed(String id, String host) {
    final i = installed[id];
    if (i == null) return;
    i.checks[host] = (passed: DateTime.now().millisecondsSinceEpoch, lasted: i.checks[host]?.lasted);
    _saveChecks();
    notifyListeners();
  }

  /// Asked for a check again, so the last pass lasted until now.
  void _checkNeeded(String id, String host) {
    final i = installed[id], was = i?.checks[host];
    if (i == null || was?.passed == null) return;
    i.checks[host] = (passed: null, lasted: DateTime.now().millisecondsSinceEpoch - was!.passed!);
    _saveChecks();
  }

  /// If it comes within a minute.
  void showNextCheck(String id) => _showCheck[id] = DateTime.now().add(const Duration(minutes: 1));

  /// Hidden page for `host.browser.run`, with `cookie` being what the extension's jar sends there
  /// (a passed check, say). Null where the device has no web view.
  Future<String?> Function(BrowserRun run, String cookie, String owner)? browserRun;

  /// Cronet or URLSession, made where the extensions' requests run.
  final PlatformClient platformTransport;

  Extensions(this.dir, this.secrets, this.settings, this.sources,
      {required this.file, this.checksFile, required this.storage, RepoClient Function(NetConfig)? repoClient, PlatformClient platform = dartClient})
      : platformTransport = platform,
        repoClient = repoClient ?? ((net) => RepoClient(net: net));

  /// Whether [id] says everything its site has is adult.
  bool isAdult(String id) => installed[id]?.manifest['adult'] == true;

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
        platform: client(settings.b('net.cronet')));
  }

  /// The platform's client (Cronet, URLSession) once for all of Hon, extensions and the app's
  /// own requests alike: one engine, one connection pool, closed while nothing is asked of it.
  SharedTransport? _shared;
  Transport Function()? _sharedClient;

  /// [platformTransport] through the shared isolate once it runs; the same function each time,
  /// so a caller can tell when it changed.
  Transport Function()? client(bool enabled) => !enabled ? null : (_sharedClient ?? platformTransport(true));

  /// Called when [client] gives another function: the shared isolate started or died.
  void Function()? onClientChanged;

  Future<void> _share() async {
    final make = platformTransport(true);
    if (make == null || _shared != null) return;
    try {
      _shared = await SharedTransport.start(make, onDied: () {
        // Each extension makes its own from here on; running ones restart to drop the dead one.
        _shared = null;
        _sharedClient = null;
        onClientChanged?.call();
        unawaited(reconfigure());
      });
      _sharedClient = _shared!.factory;
      onClientChanged?.call();
    } catch (e) {
      // Each extension makes its own then.
      debugPrint('Shared network client failed to start: $e');
    }
  }

  File _file(String id, {required bool packed}) => File(p.join(dir.path, '$id.${packed ? 'honx' : 'js'}'));

  File _themeFile(String id) => File(p.join(dir.path, 'themes', '$id.js'));

  final _themeCode = <String, String>{};

  Future<String> _readTheme(String id) async => _themeCode[id] ??= await _themeFile(id).readAsString();

  /// Paths of the files in [dir] and its themes folder, relative to [dir].
  Future<Set<String>> _listFiles() async {
    Future<List<String>> names(Directory d) async {
      try {
        return [await for (final e in d.list(followLinks: false)) if (e is File) p.relative(e.path, from: dir.path)];
      } on FileSystemException {
        return const [];
      }
    }

    final both = await Future.wait([names(dir), names(Directory(p.join(dir.path, 'themes')))]);
    return {...both[0], ...both[1]};
  }

  Future<String> _sitePackageCode(Installed i) async => Extension.themedCode(await _readTheme(i.theme!), i.siteConfig);

  static String get _missing => tr('Its file is missing; install it again');

  Future<bool> _hasCode(Installed i, Set<String>? files) async {
    final need = i.theme == null ? [_file(i.id, packed: true), _file(i.id, packed: false)] : [_themeFile(i.theme!)];
    if (files != null) return need.any((f) => files.contains(p.relative(f.path, from: dir.path)));
    for (final f in need) {
      if (await f.exists()) return true;
    }
    return false;
  }

  /// What the extension's engine runs, read the first time it starts. A failure shows on its row
  /// and fails that call; the next call tries again.
  Future<ExtensionCode> _codeOf(Installed i) async {
    final String message;
    try {
      final package = i.theme == null ? ExtensionPackage.fromBytes(await _read(i.id)) : ExtensionPackage(await _sitePackageCode(i));
      if (errors.remove(i.id) != null) notifyListeners();
      return (code: package.code, files: package.files);
    } on FileSystemException {
      message = _missing;
    } on ExtensionException catch (e) {
      message = e.message;
    }
    errors[i.id] = message;
    notifyListeners();
    throw ExtensionException(ExtensionException.load, message);
  }

  Future<Uint8List> _read(String id) async {
    final honx = _file(id, packed: true);
    return (await honx.exists() ? honx : _file(id, packed: false)).readAsBytes();
  }

  static Map _object(Object? j) => j is Map ? j : throw const FormatException('Not an object');

  Future<void> load() async {
    final j = await file.readAs(_object);
    if (j != null) {
      for (final r in (j['repos'] as List?) ?? const []) {
        if (r is Map) repos.add(TrustedRepo.fromJson(r));
      }
      if (j['gone'] case final Map gone) _gone.addAll({for (final e in gone.entries) '${e.key}': '${e.value}'});
      for (final e in (j['installed'] as List?) ?? const []) {
        final i = Installed.fromJson(e);
        if (i != null) installed[i.id] = i;
      }
      for (final t in (j['themes'] as List?) ?? const []) {
        final x = InstalledTheme.fromJson(t);
        if (x != null) themes[x.id] = x;
      }
      lastChecked = DateTime.tryParse('${j['checked'] ?? ''}');
    }
    if (checksFile case final f?) {
      final checks = await f.readAs(_object);
      if (checks != null) {
        for (final i in installed.values) {
          i.checks = Installed.checksFromJson(checks[i.id]);
        }
      } else if (installed.values.any((i) => i.checks.isNotEmpty)) {
        // Read from an older extensions.json: they move.
        _saveChecks();
      }
    }
    if (_bindToPinned()) _save();
    await _share();
    final files = await _listFiles();
    for (final i in installed.values) {
      await _activate(i, null, files);
      if (i.dev != null) _watch(i.id, i.dev!);
    }
    notifyListeners();
  }

  /// What was installed before keys were recorded takes its repo's pinned keys, while that repo
  /// is still added. What has none stays unbound: no updates until the user replaces it.
  bool _bindToPinned() {
    var changed = false;
    for (final x in [
      for (final i in installed.values) (i.repo, i.keys, (List<String> k) => i.keys = k),
      for (final t in themes.values) (t.repo, t.keys, (List<String> k) => t.keys = k),
    ]) {
      final (url, keys, set) = x;
      if (keys.isNotEmpty || url == null) continue;
      final pinned = repos.where((r) => r.url == url).firstOrNull?.keys ?? const [];
      if (pinned.isEmpty) continue;
      set([...pinned]);
      changed = true;
    }
    return changed;
  }

  /// The keys to record for what comes from [repo]: those it lists, plus the one that signed
  /// it when a replaced key signs the index that drops it.
  static List<String> _keysOf(Repo repo) => repo.signer == null ? const [] : {...repo.keys, repo.signer!}.toList();

  /// Whether [repo], read from [url], speaks for what came with [keys] from [from].
  bool _vouches(List<String> keys, String? from, Repo repo, String url) => keys.isNotEmpty
      ? repo.signer != null && keys.contains(repo.signer)
      : from != null && from == url && repos.any((r) => r.url == url);

  /// Whether [repo] may update [id]: it's signed by the keys [id] came with, or for one from an
  /// unsigned repo, it is that repo. Any other copy replaces it ([OtherSource]).
  bool sameSource(String id, Repo repo) {
    final i = installed[id];
    return i != null && i.dev == null && _vouches(i.keys, i.repo, repo, repo.url.toString());
  }

  /// What [repo] could update but doesn't list, and no other repo read so far does: it was taken
  /// out of there.
  List<Installed> leftBy(Repo repo) {
    final others = [for (final MapEntry(:key, :value) in _fetched.entries) if (key != repo.url.toString() && repos.any((r) => r.url == key)) value];
    return [
      for (final i in installed.values)
        if (sameSource(i.id, repo) && ![repo, ...others].any((r) => _lists(r, i))) i,
    ];
  }

  bool _lists(Repo repo, Installed i) => sameSource(i.id, repo) && repo.extensions.any((e) => e.id == i.id);

  /// Sets [Installed.unlisted] from a check that read [read] and couldn't read [missed]. What a
  /// missed repo might still list stays as it was.
  void _markUnlisted(List<Repo> read, List<TrustedRepo> missed) {
    var changed = false;
    for (final i in installed.values) {
      final from = [for (final r in read) if (sameSource(i.id, r)) r];
      final bool now;
      if (from.any((r) => _lists(r, i))) {
        now = false;
      } else if (from.isEmpty || missed.any((r) => r.url == i.repo || r.keys.any(i.keys.contains))) {
        continue;
      } else {
        now = true;
      }
      if (i.unlisted == now) continue;
      i.unlisted = now;
      changed = true;
    }
    if (changed) _save();
  }

  /// A repo whose keys changed (signed by a key we hold): what came with the old ones follows.
  void _followKeys(Repo repo, String url) {
    final now = _keysOf(repo);
    if (now.isEmpty) return;
    var changed = false;
    for (final i in installed.values) {
      if (i.dev != null || listEquals(i.keys, now) || !_vouches(i.keys, i.repo, repo, url)) continue;
      i.keys = now;
      changed = true;
    }
    for (final t in themes.values) {
      if (listEquals(t.keys, now) || !_vouches(t.keys, t.repo, repo, url)) continue;
      t.keys = now;
      changed = true;
    }
    if (changed) _save();
  }

  static List<String> _loginCookiesOf(Map<String, Object?> m) => [for (final c in ((m['login'] as Map?)?['cookies'] as List?) ?? const []) '$c'];

  static bool _covered(List<String> list, String host) {
    final h = host.toLowerCase();
    return list.any((d) => h == d || h.endsWith('.$d'));
  }

  /// What [next] may reach or read that [was] could not: hosts it may fetch (or send secrets to)
  /// beyond the old ones, and sign-in cookies it no longer hides from itself.
  static ({List<String> hosts, List<String> cookies}) _widening(Map<String, Object?> was, Map<String, Object?> next) {
    final oldHosts = Extension.hostsOf(was), oldReach = Extension.reachOf(was), cookies = _loginCookiesOf(next);
    return (
      hosts: {
        for (final h in Extension.hostsOf(next)) if (!_covered(oldHosts, h)) h,
        for (final h in Extension.reachOf(next)) if (!_covered(oldReach, h)) h,
      }.toList(),
      cookies: [for (final c in _loginCookiesOf(was)) if (!cookies.contains(c)) c],
    );
  }

  /// Throws [WiderReach] when any of [changes] (old manifest, new one) widens, unless an OK in
  /// [approved] already covers it.
  static void _checkReach(String id, String name, Iterable<(Map<String, Object?>, Map<String, Object?>)> changes, List<WiderReach> approved) {
    final hosts = <String>{}, cookies = <String>{};
    for (final (was, next) in changes) {
      final w = _widening(was, next);
      hosts.addAll(w.hosts);
      cookies.addAll(w.cookies);
    }
    if (hosts.isEmpty && cookies.isEmpty) return;
    final wider = WiderReach(id, name, hosts.toList(), cookies.toList());
    if (approved.any((a) => a.id == id && a.covers(wider))) return;
    throw wider;
  }

  /// Before code from somewhere else takes over [id]: stops it and drops its sign-in, cookies,
  /// browser identities and stored data, which belonged to the old code.
  Future<void> _forget(String id, Map<String, Object?> manifest) async {
    unawaited(_watches.remove(id)?.cancel());
    final src = sources.remove(id);
    if (src is ExtensionSource) await src.ext.dispose();
    _saveCookies.remove(id)?.cancel();
    _signedIn.remove(id);
    await secrets.set('ext.$id.cookies', '');
    await secrets.set('ext.$id.agents', '');
    for (final k in Extension.secretKeysOf(manifest)) {
      await secrets.set('ext.$id.secret.$k', '');
    }
    await storage.write(id, const {});
  }

  void _saveChecks() => checksFile?.schedule(() => {
        for (final i in installed.values)
          if (i.checks.isNotEmpty) i.id: i.checksToJson(),
      });

  void _save() => file.schedule(() => {
        'repos': [for (final r in repos) r.toJson()],
        'installed': [for (final i in installed.values) i.toJson()],
        if (themes.isNotEmpty) 'themes': [for (final t in themes.values) t.toJson()],
        if (_gone.isNotEmpty) 'gone': _gone,
        'checked': ?lastChecked?.toIso8601String(),
      });

  /// The names of extensions uninstalled, by id: titles in the library may still be theirs.
  final _gone = <String, String>{};

  /// Keeps [names] (by source id) for titles brought in from another app.
  void nameMissing(Map<String, String> names) {
    _gone.addAll(names);
    _save();
    notifyListeners();
  }

  /// The title at [path] on [id]'s site, by its extension's link rules; null when they don't know it.
  Gallery? pageAt(String id, String path) {
    final src = sources[id], m = installed[id]?.manifest;
    if (src == null || m == null) return null;
    for (final link in path.startsWith('http') ? [path] : [for (final k in const ['hosts', 'fetchHosts']) for (final h in m[k] as List? ?? const []) 'https://$h/${path.replaceFirst('/', '')}']) {
      if (src.parseLink(link) case final g?) return g;
    }
    return null;
  }

  /// What a manifest says of [id]'s looks (name, icon), as far as it's known when it isn't installed.
  Map<String, Object?> looksOf(String id) {
    if (installed[id] case final i?) return i.manifest;
    for (final r in _fetched.values) {
      for (final e in r.extensions) {
        if (e.id == id) return {...e.entry, 'name': e.name};
      }
    }
    return {'name': ?_gone[id]};
  }

  /// Without [package], the code is read when the extension is first called; [files] (names in
  /// the extensions folder and its themes folder) saves looking each one up when loading them all.
  Future<void> _activate(Installed i, [ExtensionPackage? package, Set<String>? files]) async {
    final old = sources.remove(i.id);
    if (old is ExtensionSource) await old.ext.dispose();
    errors.remove(i.id);
    if (package == null && !await _hasCode(i, files)) {
      errors[i.id] = _missing;
      return;
    }
    final src = sources[i.id] = ExtensionSource(_build(i.id, i.manifest, package, i.settings, load: () => _codeOf(i)))
      ..append = i.append
      ..defaultFilters = i.filters;
    _signedIn[i.id] = src.signedIn;
  }

  /// [package] as a source wired like an installed one (network, cookies, checks, the user's
  /// settings for it), without installing it. [persist] off keeps cookies and storage in memory.
  Extension _build(String id, Map<String, Object?> manifest, ExtensionPackage? package, Map<String, Object?> values,
      {bool persist = true, Future<ExtensionCode> Function()? load}) {
    final name = manifest['name'] as String? ?? id;
    return Extension(
      code: package?.code,
      files: package?.files ?? const {},
      load: package == null ? load : null,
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
      onBrowserCheck: (url, cookies, onScreen) async {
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
        final took = Stopwatch()..start();
        final shown = asked != null && asked.isAfter(DateTime.now());
        try {
          final got = await pass(name, url, cookies, show: shown, onScreen: onScreen);
          Telemetry.log('check', {'src': id, 'host': url.host, 'ms': took.elapsedMilliseconds, 'shown': shown, 'passed': got != null, if (got != null) 'agent': got.userAgent});
          if (got != null) checkPassed(id, url.host);
          return got;
        } catch (e) {
          Telemetry.log('check', {'src': id, 'host': url.host, 'ms': took.elapsedMilliseconds, 'shown': shown, 'passed': false, 'error': '$e'});
          rethrow;
        }
      },
      onBrowserRun: (r) async {
        final run = browserRun;
        if (run == null) {
          throw StateError(tr('{host} needs a web page to run in, and Hon has none on this device', {'host': r.url.host}));
        }
        final src = sources[id];
        if (src is! ExtensionSource) return run(r, '', '');
        // A page given a sign-in gets a profile of its own, so no other extension's page sees it.
        return run(r, src.ext.cookieHeader(r.url), src.ext.sendsSignIn(r.url) ? id : '');
      },
      onChallenge: (host, {required hadPass, passAge, required agent}) => Telemetry.log('challenge', {
        'src': id, 'host': host, 'hadPass': hadPass, if (passAge != null) 'passAgeS': passAge.inSeconds, 'agent': agent, //
      }),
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
    // Pages show only whether you're signed in. Notifying on other cookie changes rebuilt every
    // page that shows extensions, covered ones too, all through a search of many sources.
    final signedIn = sources[id]?.signedIn ?? false;
    if (_signedIn[id] != signedIn) {
      _signedIn[id] = signedIn;
      notifyListeners();
    }
  }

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
    await checksFile?.flush();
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

  /// From [repo], or an update when [entry] is already installed from it ([sameSource]). An
  /// update that reaches further installs only if [ask] agrees; false when it didn't. Over a copy
  /// from elsewhere it throws [OtherSource], unless [replace], which drops that copy's sign-in first.
  Future<bool> install(RepoEntry entry, Repo repo, {bool replace = false, AskReach? ask}) async =>
      await _reaching(ask, (ok) => _installEntry(entry, repo, replace: replace, approved: ok)) == null;

  /// Runs [run] with the OKs given so far. Each time it would reach further it [ask]s, and runs
  /// again once the user agrees: a themed site can need one for its theme and one of its own.
  /// Returns what it would still reach, or null once it ran.
  static Future<WiderReach?> _reaching(AskReach? ask, Future<void> Function(List<WiderReach> ok) run) async {
    final ok = <WiderReach>[];
    while (true) {
      try {
        await run(ok);
        return null;
      } on WiderReach catch (w) {
        if (ask == null || !await ask(w)) return w;
        ok.add(w);
      }
    }
  }

  Future<void> _installEntry(RepoEntry entry, Repo repo, {bool replace = false, List<WiderReach> approved = const []}) async {
    await Telemetry.span('install', () async {
      final url = repo.url.toString(), have = installed[entry.id];
      final same = have != null && sameSource(entry.id, repo);
      if (have != null && !same && !replace) throw OtherSource(entry.id, '${have.manifest['name'] ?? entry.id}');
      final theme = repo.themes.where((t) => t.id == entry.theme).firstOrNull;
      if (theme != null && entry.config != null) {
        _checkTheme(theme, repo);
        await _ensureTheme(theme, repo, approved: approved);
        if (have != null && !same) await _forget(entry.id, have.manifest);
        await _installSite(theme.id, entry.config!, repo: url, keys: _keysOf(repo), approved: same ? approved : const [], check: same);
        return;
      }
      final d = await repoClient(net).download(entry);
      if (same) _checkReach(entry.id, entry.name, [(have.manifest, checkHonManifest(d.manifest))], approved);
      if (have != null && !same) await _forget(entry.id, have.manifest);
      await _install(d.bytes, repo: url, keys: _keysOf(repo), checked: true);
    }, {'src': entry.id});
  }

  /// A theme installed from another source can't be replaced from [repo]: its sites would all
  /// run code they didn't come with.
  void _checkTheme(RepoTheme t, Repo repo) {
    final have = themes[t.id];
    if (have == null || _vouches(have.keys, have.repo, repo, repo.url.toString())) return;
    throw RepoException(
        'otherTheme',
        plural(sitesOn(t.id), 'Uses the theme {name} from another repo. Uninstall its site first, then install it here.',
            'Uses the theme {name} from another repo. Uninstall its {n} sites first, then install it here.', {'name': have.name}));
  }

  /// [t] at least at the repo's version: downloaded when missing or older, and its sites
  /// started again with the new code. Throws [WiderReach] when the new code would let a site
  /// reach further, unless an OK in [approved] covers it.
  Future<void> _ensureTheme(RepoTheme t, Repo repo, {List<WiderReach> approved = const []}) async {
    _checkTheme(t, repo);
    final have = themes[t.id];
    if (have != null && compareVersions(t.version, have.version) <= 0) return;
    final d = await repoClient(net).downloadTheme(t);
    final sites = [...installed.values.where((i) => i.theme == t.id)];
    final next = <String, Map<String, Object?>>{};
    for (final i in sites) {
      try {
        next[i.id] = checkHonManifest(await Extension.readThemedManifest(d.code, i.siteConfig));
      } on ExtensionException catch (e) {
        errors[i.id] = e.message;
      }
    }
    _checkReach(t.id, '${d.manifest['name'] ?? t.name}', [for (final i in sites) if (next[i.id] case final m?) (i.manifest, m)], approved);
    await dir.create(recursive: true);
    final f = _themeFile(t.id);
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsBytes(d.bytes, flush: true);
    await tmp.rename(f.path);
    _themeCode[t.id] = d.code;
    themes[t.id] = InstalledTheme(t.id, d.manifest['version'] as String, d.sha256, d.manifest, repo: repo.url.toString(), keys: _keysOf(repo));
    held.remove(t.id);
    _save();
    for (final i in sites) {
      if (next[i.id] case final m?) {
        i.manifest = m;
        await _activate(i);
      }
    }
    notifyListeners();
  }

  /// For a user's own site on a theme a repo lists but nothing installed uses yet.
  Future<void> installTheme(RepoTheme t, Repo repo) => _ensureTheme(t, repo);

  Future<Map<String, Object?>> _siteManifest(String theme, Map<String, Object?> config) async =>
      checkHonManifest(await Extension.readThemedManifest(await _readTheme(theme), config));

  /// Config keys a user may not change: they name the site and its version.
  static const _fixed = {'id', 'version'};

  /// With [check], an update: throws [WiderReach] when the site would reach further than the
  /// installed one, unless an OK in [approved] covers it.
  Future<String> _installSite(String theme, Map<String, Object?> config,
      {String? repo, List<String> keys = const [], List<WiderReach> approved = const [], bool check = false}) async {
    final id = config['id'] as String;
    final old = installed[id];
    final overrides = {...?old?.overrides}..removeWhere((k, _) => _fixed.contains(k));
    final manifest = await _siteManifest(theme, {...config, ...overrides});
    if (check && old != null) _checkReach(id, '${manifest['name'] ?? id}', [(old.manifest, manifest)], approved);
    await dir.create(recursive: true);
    // The same site as one file, from before.
    for (final f in [_file(id, packed: true), _file(id, packed: false)]) {
      if (await f.exists()) await f.delete();
    }
    final i = installed[id] = Installed(id, config['version'] as String, sha256.convert(utf8.encode(jsonEncode(config))).toString(), manifest,
        repo: repo,
        keys: keys,
        settings: old?.settings,
        append: old?.append ?? '',
        filters: old?.filters,
        checks: old?.checks,
        theme: theme,
        config: config,
        overrides: overrides);
    _save();
    await _activate(i);
    notifyListeners();
    return id;
  }

  /// A site the user adds on an installed theme. [config] has at least id, name, site and
  /// languages; it starts at version 1.0.0 and only follows the theme's updates.
  Future<String> addSite(String theme, Map<String, Object?> config) async {
    if (!themes.containsKey(theme)) throw StateError(tr('That theme is not installed'));
    final id = config['id'];
    if (id is! String || installed.containsKey(id)) {
      throw StateError(tr('{name} is already installed', {'name': installed[id]?.manifest['name'] ?? id}));
    }
    return _installSite(theme, {...config, 'version': '1.0.0'});
  }

  /// The user's changes to a themed site's config (an address that moved, say); empty undoes
  /// them. Throws [ExtensionException] when the theme can't make a site of them.
  Future<void> setSiteOverrides(String id, Map<String, Object?> overrides) async {
    final i = installed[id];
    if (i == null || i.theme == null) return;
    final next = {...overrides}..removeWhere((k, v) => _fixed.contains(k) || v == null || i.config?[k] == v);
    final manifest = await _siteManifest(i.theme!, {...?i.config, ...next});
    i
      ..overrides = next
      ..manifest = manifest;
    _save();
    await _activate(i);
    notifyListeners();
  }

  /// `.js` or `.honx`. Over an installed extension it throws [OtherSource], unless [replace]:
  /// nothing says a file comes from whoever wrote the installed one, so its sign-in is dropped.
  Future<String> installFile(Uint8List bytes, {bool replace = false}) => _install(bytes, replace: replace);

  Future<String> installCode(String code, {bool replace = false}) => _install(utf8.encode(code), replace: replace);

  /// Over an installed extension it throws [OtherSource] unless [replace], which drops that one's
  /// sign-in first, or it's the same: [install] [checked] the repo's keys, or the same development
  /// source. A reload must stay the extension it was ([reload]).
  Future<String> _install(Uint8List bytes,
      {String? repo, List<String> keys = const [], String? dev, bool checked = false, bool replace = false, String? reload}) async {
    final package = ExtensionPackage.fromBytes(bytes);
    final manifest = checkHonManifest(await package.readManifest());
    final id = manifest['id'] as String;
    if (reload != null && id != reload) {
      throw ExtensionException(ExtensionException.load, tr('The reloaded code is another extension ({id}); load it on its own', {'id': id}));
    }
    final have = installed[id];
    if (have != null && !checked && !(dev != null && have.dev == dev)) {
      if (!replace) throw OtherSource(id, '${have.manifest['name'] ?? id}');
      await _forget(id, have.manifest);
    }
    await dir.create(recursive: true);
    final file = _file(id, packed: package.packed), other = _file(id, packed: !package.packed);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(file.path);
    if (await other.exists()) await other.delete();
    final old = installed[id];
    final i = installed[id] = Installed(id, manifest['version'] as String, sha256.convert(bytes).toString(), manifest,
        repo: repo, keys: keys, dev: dev, settings: old?.settings, append: old?.append ?? '', filters: old?.filters);
    _save();
    await _activate(i, package);
    notifyListeners();
    return id;
  }

  /// Along with its sign-in, password settings and stored data.
  Future<void> uninstall(String id) async {
    stopDev(id);
    final i = installed.remove(id);
    if (i?.manifest['name'] case final String name) _gone[id] = name;
    errors.remove(id);
    held.remove(id);
    await _forget(id, i?.manifest ?? const {});
    final theme = i?.theme;
    final unused = theme != null && !installed.values.any((x) => x.theme == theme);
    if (unused) {
      themes.remove(theme);
      _themeCode.remove(theme);
    }
    for (final f in [_file(id, packed: true), _file(id, packed: false), if (unused) _themeFile(theme)]) {
      try {
        await f.delete();
      } on FileSystemException {
        // Already gone.
      }
    }
    _save();
    notifyListeners();
  }

  /// Newest versions only. Repos that fail are skipped and listed in [failed]. An extension or
  /// theme updates only from an index signed by the keys it came with (any repo serving it), or
  /// from the same unsigned repo while it's added; one from a file never updates by itself.
  Future<List<ExtensionUpdate>> updates({Map<String, String>? failed}) async {
    final best = <String, ExtensionUpdate>{};
    final newThemes = <String, ThemeUpdate>{};
    _conversions.clear();
    final read = <Repo>[], missed = <TrustedRepo>[];
    for (final r in [...repos]) {
      final Repo repo;
      try {
        repo = await repoClient(net).fetch(r.url, pinned: r.keys);
      } on RepoException catch (e) {
        failed?[r.name] = e.message;
        missed.add(r);
        continue;
      }
      if (repo.keys.isNotEmpty && !listEquals(repo.keys, r.keys)) {
        // A new key list signed by a pinned key is how a repo changes keys.
        r.keys = repo.keys;
        _save();
      }
      _fetched[r.url] = repo;
      read.add(repo);
      _followKeys(repo, r.url);
      for (final t in repo.themes) {
        final have = themes[t.id];
        if (have == null || compareVersions(t.version, have.version) <= 0) continue;
        if (!_vouches(have.keys, have.repo, repo, r.url)) continue;
        final had = newThemes[t.id];
        if (had == null || compareVersions(t.version, had.theme.version) > 0) newThemes[t.id] = (installed: have, theme: t, repo: r.url);
      }
      for (final e in repo.extensions) {
        final i = installed[e.id];
        if (i == null || i.dev != null) continue;
        // A user's own site on a theme only follows the theme.
        if (i.theme != null && i.repo == null) continue;
        if (!_vouches(i.keys, i.repo, repo, r.url)) continue;
        final c = compareVersions(e.version, i.version);
        // The same version as one file: it becomes a site on the theme, quietly.
        if (c == 0 && i.theme == null && e.theme != null) _conversions.add((installed: i, entry: e, repo: r.url));
        if (c <= 0) continue;
        final had = best[e.id];
        if (had == null || compareVersions(e.version, had.entry.version) > 0) best[e.id] = (installed: i, entry: e, repo: r.url);
      }
    }
    _markUnlisted(read, missed);
    themeUpdates = newThemes.values.toList();
    return best.values.toList();
  }

  /// What the added repos offer, as the last check read them.
  List<({RepoEntry entry, Repo repo})> get listed => [for (final r in _fetched.values) for (final e in r.extensions) (entry: e, repo: r)];

  /// Repos as the last check read them, by link.
  final _fetched = <String, Repo>{};
  final _conversions = <ExtensionUpdate>[];

  /// An update that would reach further installs only if [ask] agrees; until then it waits in
  /// [held] and this is false.
  Future<bool> update(ExtensionUpdate u, {AskReach? ask}) async {
    final repo = _fetched[u.repo];
    if (repo == null) throw RepoException(RepoException.network, tr('Check for updates again first'));
    final wider = await _reaching(ask, (ok) => _installEntry(u.entry, repo, approved: ok));
    if (wider == null) available.removeWhere((x) => x.installed.id == u.installed.id);
    return _settled(u.installed.id, wider, asked: ask != null);
  }

  /// Keeps [wider] in [held] for the user, or clears what [id] waited for once it's in.
  bool _settled(String id, WiderReach? wider, {required bool asked}) {
    if (wider == null) {
      held.remove(id);
      _refused.remove(id);
    } else {
      held[wider.id] = wider;
      if (asked) _refused[wider.id] = wider;
    }
    notifyListeners();
    return wider == null;
  }

  /// Updates waiting for the user to agree to what they'd newly reach, by extension or theme id.
  final held = <String, WiderReach>{};
  final _refused = <String, WiderReach>{};

  /// Whether the user was asked about [wider] since the start and kept what they have.
  bool refused(WiderReach wider) => _refused[wider.id]?.covers(wider) ?? false;

  /// Whether [id]'s update waits for the user: its own, or its theme's.
  bool waitsForOk(String id) => held.containsKey(id) || held.containsKey(installed[id]?.theme);

  /// Newer themes from the last check.
  List<ThemeUpdate> themeUpdates = [];
  List<ThemeUpdate> get pendingThemes => [
        for (final u in themeUpdates)
          if (themes[u.installed.id] case final t? when compareVersions(u.theme.version, t.version) > 0) u,
      ];

  /// As [update], for a theme.
  Future<bool> updateTheme(ThemeUpdate u, {AskReach? ask}) async {
    final repo = _fetched[u.repo];
    if (repo == null) throw RepoException(RepoException.network, tr('Check for updates again first'));
    return _settled(u.installed.id, await _reaching(ask, (ok) => _ensureTheme(u.theme, repo, approved: ok)), asked: ask != null);
  }

  /// How many sites use [theme].
  int sitesOn(String theme) => installed.values.where((i) => i.theme == theme).length;

  /// From the last check, still newer than what's installed.
  List<ExtensionUpdate> available = [];
  List<ExtensionUpdate> get pending => [
        for (final u in available)
          if (installed[u.installed.id] case final i? when i.dev == null && compareVersions(u.entry.version, i.version) > 0) u,
      ];
  DateTime? lastChecked;
  bool checking = false;

  /// While several update, one after another.
  bool get updating => _updating > 0;
  var _updating = 0;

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
      for (final c in [..._conversions]) {
        try {
          await install(c.entry, _fetched[c.repo]!);
        } on Exception {
          // Stays one file (also when the theme would reach further); the next check tries again.
        }
      }
    } finally {
      checking = false;
      notifyListeners();
    }
    if (updateMode == 'auto' && !manual) await updateAll(auto: true);
  }

  /// Everything that needs no OK first; then, with [ask], each update that would reach further,
  /// asking once per extension or theme.
  Future<void> updateAll({bool auto = false, AskReach? ask}) async {
    final done = <String>[], failed = <String, String>{}, declined = <String>{};
    Future<void> each(String name, Future<bool> Function() run) async {
      try {
        if (await run()) done.add(name);
      } on RepoException catch (e) {
        failed[name] = e.message;
      } on ExtensionException catch (e) {
        failed[name] = e.message;
      } on ArgumentError catch (e) {
        failed[name] = '${e.message}';
      }
    }

    String nameOf(ExtensionUpdate u) => '${u.entry.name.isEmpty ? u.installed.manifest['name'] ?? u.installed.id : u.entry.name}';
    _updating++;
    try {
      for (final t in pendingThemes) {
        await each(t.installed.name, () => updateTheme(t));
      }
      for (final u in pending) {
        await each(nameOf(u), () => update(u));
      }
      if (ask != null) {
        Future<bool> once(WiderReach w) async {
          if (declined.contains(w.id)) return false;
          final yes = await ask(w);
          if (!yes) declined.add(w.id);
          return yes;
        }

        // Taken before asking: a site held by its theme no longer looks held once the theme is in.
        final heldThemes = [for (final t in pendingThemes) if (held.containsKey(t.installed.id)) t];
        final heldSites = [for (final u in pending) if (waitsForOk(u.installed.id) || held.containsKey(u.entry.theme)) u];
        for (final t in heldThemes) {
          await each(t.installed.name, () => updateTheme(t, ask: once));
        }
        for (final u in heldSites) {
          await each(nameOf(u), () => update(u, ask: once));
        }
      }
    } finally {
      _updating--;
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
  /// until [stopDev]. Over an installed extension from elsewhere, as [installFile].
  Future<String> loadDev(String source, {bool replace = false}) async {
    final code = await watchExtension(source).first;
    final id = await _install(code, dev: source, replace: replace);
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
        await _install(code, dev: source, reload: id);
      } on Exception catch (e) {
        errors[id] = '$e';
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

  ExtensionSource? _source(String id) => _trials[id] ?? switch (sources[id]) { final ExtensionSource s => s, _ => null };

  @override
  Future<void> slot(String source, Uri u, {bool later = false, bool Function()? wanted}) async {
    final ext = _source(source)?.ext;
    if (ext == null) return;
    final took = Stopwatch()..start();
    await ext.slot(u, later: later, wanted: wanted);
    if (took.elapsedMilliseconds > 50) Telemetry.log('siteWait', {'source': source, 'ms': took.elapsedMilliseconds, 'later': later});
  }

  @override
  void retryAfter(String source, String host, Duration wait) => _source(source)?.ext.retryAfter(host, wait);

  @override
  void dispose() {
    for (final w in _watches.values) {
      unawaited(w.cancel());
    }
    for (final s in running) {
      unawaited(s.ext.dispose());
    }
    unawaited(_shared?.close());
    super.dispose();
  }
}
