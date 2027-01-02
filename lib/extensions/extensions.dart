import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/backup.dart' show BackedUpExtensions, NotInstalled;
import '../core/models.dart' show Gallery;
import '../core/secrets.dart';
import '../core/settings.dart';
import '../core/store.dart';
import '../sources/source.dart';
import 'answer_reader.dart';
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

/// The version an extension or theme had before its last update, or left by going back. Its code
/// is in `<dir>/previous`; a site on a theme has only its [config] to keep.
class PreviousVersion {
  final String version, sha256;
  final Map<String, Object?> manifest;
  final String? theme;
  final Map<String, Object?>? config;
  const PreviousVersion(this.version, this.sha256, this.manifest, {this.theme, this.config});

  Map<String, Object?> toJson() => {'version': version, 'sha256': sha256, 'manifest': manifest, 'theme': ?theme, 'config': ?config};

  static PreviousVersion? fromJson(Object? j) => j is Map && j['version'] is String && j['manifest'] is Map
      ? PreviousVersion(j['version'] as String, '${j['sha256']}', (j['manifest'] as Map).cast(), theme: j['theme'] as String?, config: (j['config'] as Map?)?.cast())
      : null;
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

  /// What [Extensions.goBack] goes to, and the version the user went back from: only a newer one
  /// than that is an update.
  PreviousVersion? previous;
  String? skipped;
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
      this.unlisted = false,
      this.previous,
      this.skipped})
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
        'previous': ?previous?.toJson(),
        'skipped': ?skipped,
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
        unlisted: j['unlisted'] == true,
        previous: PreviousVersion.fromJson(j['previous']),
        skipped: j['skipped'] as String?);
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

  /// As [Installed.previous] and [Installed.skipped].
  PreviousVersion? previous;
  String? skipped;
  InstalledTheme(this.id, this.version, this.sha256, this.manifest, {this.repo, List<String>? keys, this.previous, this.skipped}) : keys = keys ?? [];

  String get name => '${manifest['name'] ?? id}';

  /// The theme's own fields for a site, beyond address, name and languages.
  List<Map<String, Object?>> get fields => [for (final f in (manifest['fields'] as List?) ?? const []) if (f is Map) f.cast()];

  Map<String, Object?> toJson() =>
      {'id': id, 'version': version, 'sha256': sha256, 'manifest': manifest, 'repo': ?repo, if (keys.isNotEmpty) 'keys': keys, 'previous': ?previous?.toJson(), 'skipped': ?skipped};

  static InstalledTheme? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['manifest'] is! Map) return null;
    return InstalledTheme(j['id'] as String, '${j['version']}', '${j['sha256']}', (j['manifest'] as Map).cast(),
        repo: j['repo'] as String?, keys: _strings(j['keys']), previous: PreviousVersion.fromJson(j['previous']), skipped: j['skipped'] as String?);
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

/// An update to a new [major] version, which by SemVer may break what users have from [name], or one
/// that would let it connect to [hosts] it couldn't reach before, or read sign-in [cookies] that
/// were hidden from it. Held until the user agrees; passing this back as `approved` installs it as
/// long as the update asks for no more than this.
class NeedsOk implements Exception {
  final String id, name;
  final List<String> hosts, cookies;
  final String? major;
  NeedsOk(this.id, this.name, this.hosts, this.cookies, {this.major});

  bool covers(NeedsOk other) =>
      other.hosts.every(hosts.contains) &&
      other.cookies.every(cookies.contains) &&
      (other.major == null || major != null && majorOf(other.major!) == majorOf(major!));

  static String majorOf(String version) => version.split('.').first;

  @override
  String toString() => hosts.isNotEmpty
      ? tr('{name} would also connect to {hosts}', {'name': name, 'hosts': hosts.join(', ')})
      : cookies.isNotEmpty
          ? tr('{name} could read its sign-in cookies', {'name': name})
          : tr('{name} {version} is a big change', {'name': name, 'version': major});
}

/// Asked when an update needs the user's OK; true lets it.
typedef AskOk = Future<bool> Function(NeedsOk wider);

/// A newer theme in a repo than the one installed.
typedef ThemeUpdate = ({InstalledTheme installed, RepoTheme theme, String repo});

/// [repo]: the repo it comes from, which it counts as from once updated.
typedef ExtensionUpdate = ({Installed installed, RepoEntry entry, String repo});

/// Each runs as an [ExtensionSource] in `app.sources`, stored as `<dir>/<id>.js`, or `<id>.honx`
/// for packages with files. Sign-ins and password settings live in [Secrets]
/// (`ext.<id>.cookies`, `ext.<id>.secret.<key>`), never in files.
class Extensions extends ChangeNotifier implements SiteGate, BackedUpExtensions {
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
  /// time on screen goes through [onScreen]. `person` and `plain` as for [BrowserChecks.pass]. Null where the device has no web view.
  Future<BrowserCheckPass?> Function(String name, Uri url, List<String> cookies, {required bool show, required bool person, required bool plain, required OnScreen onScreen})? browserCheck;

  /// [BrowserChecks.hurry].
  void Function(String host)? hurryCheck;

  /// Extensions whose next check opens on screen (the user pressed Open after one failed out of
  /// sight), until when.
  final _showCheck = <String, DateTime>{};

  /// Sites keep a pass for a while; this records when.
  void checkPassed(String id, String host) {
    onLetIn(id);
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

  /// Told when the user passed [id]'s check or signed in to it, for what waits for that.
  void Function(String id) onLetIn = (_) {};

  /// If it comes within a minute.
  void showNextCheck(String id) => _showCheck[id] = DateTime.now().add(const Duration(minutes: 1));

  /// Hidden page for `host.browser.run`, with `cookie` being what the extension's jar sends there
  /// (a passed check, say). Null where the device has no web view.
  Future<String?> Function(BrowserRun run, {required String cookie, required String owner, required bool plain})? browserRun;

  /// Cronet or URLSession, made where the extensions' requests run.
  final PlatformClient platformTransport;

  /// Opens a heap of their own for the engines, where the platform has one.
  final Future<ExtensionHome?> Function()? openHome;
  Future<ExtensionHome?>? _home;

  /// Opened for the first engine. Once it's lost, or if it doesn't open, engines run beside the
  /// app's isolate for as long as Hon runs.
  Future<ExtensionHome?> _engineHome() => _home ??= () async {
        try {
          final home = await Telemetry.span('extensionHome', () async => openHome?.call());
          unawaited(home?.gone.then((_) {
            debugPrint("The extensions' engine home ended");
            _home = Future.value();
            // Running engines may have lost their network client with it. The next call starts them.
            for (final src in {...running, ..._trials.values}) {
              unawaited(src.ext.shutdown());
            }
          }));
          return home;
        } catch (e) {
          debugPrint("The extensions' engine home didn't open: $e");
          return null;
        }
      }();

  Extensions(this.dir, this.secrets, this.settings, this.sources,
      {required this.file, this.checksFile, required this.storage, Directory? indexes, RepoClient Function(NetConfig)? repoClient, PlatformClient platform = dartClient, this.openHome})
      : platformTransport = platform,
        repoClient = repoClient ?? ((net) => RepoClient(net: net, kept: indexes));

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

  final _answers = AnswerReader();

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

  /// Names [i]'s code, its theme's included.
  String _codeId(Installed i) => sha256.convert(utf8.encode('${i.sha256} ${themes[i.theme]?.sha256 ?? ''}')).toString().substring(0, 16);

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

  /// Throws [NeedsOk] when [to] is another major version than [from], or any of [changes] (old
  /// manifest, new one) widens, unless an OK in [approved] already covers it.
  static void _checkUpdate(String id, String name, Iterable<(Map<String, Object?>, Map<String, Object?>)> changes, List<NeedsOk> approved,
      {required String from, required String to}) {
    final hosts = <String>{}, cookies = <String>{};
    for (final (was, next) in changes) {
      final w = _widening(was, next);
      hosts.addAll(w.hosts);
      cookies.addAll(w.cookies);
    }
    final major = NeedsOk.majorOf(from) == NeedsOk.majorOf(to) ? null : to;
    if (hosts.isEmpty && cookies.isEmpty && major == null) return;
    final wider = NeedsOk(id, name, hosts.toList(), cookies.toList(), major: major);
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
    await _delete(_filesOf(id).map(_before));
  }

  void _saveChecks() => checksFile?.schedule(() => {
        for (final i in installed.values)
          if (i.checks.isNotEmpty) i.id: i.checksToJson(),
      });

  /// Goes up with every change of what [file] keeps.
  int get saves => _saves;
  var _saves = 0;

  void _save() {
    _saves++;
    file.schedule(_written);
  }

  Map<String, Object?> _written() => {
        'repos': [for (final r in repos) r.toJson()],
        'installed': [for (final i in installed.values) i.toJson()],
        if (themes.isNotEmpty) 'themes': [for (final t in themes.values) t.toJson()],
        if (_gone.isNotEmpty) 'gone': _gone,
        'checked': ?lastChecked?.toIso8601String(),
      };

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
    final src = sources[i.id] = ExtensionSource(_build(i.id, i.manifest, package, i.settings, load: () => _codeOf(i)), codeId: _codeId(i))
      ..append = i.append
      ..defaultFilters = i.filters
      ..onBroken = () => unawaited(lookForFix(i.id));
    _signedIn[i.id] = src.signedIn;
  }

  /// [package] as a source wired like an installed one (network, cookies, checks, the user's
  /// settings for it), without installing it. [persist] off keeps cookies and storage in memory.
  Extension _build(String id, Map<String, Object?> manifest, ExtensionPackage? package, Map<String, Object?> values,
      {bool persist = true, Future<ExtensionCode> Function()? load}) {
    final name = manifest['name'] as String? ?? id, plain = manifest['plainBrowser'] == true;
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
      home: _engineHome,
      readLong: _answers.read,
      onCookies: persist ? (jar) => _keepCookies(id, jar) : null,
      agents: _agents(id),
      onAgents: persist ? (a) => unawaited(secrets.set('ext.$id.agents', a.isEmpty ? '' : jsonEncode(a))) : null,
      onBrowserCheck: (url, cookies, onScreen, {required person}) async {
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
          final got = await pass(name, url, cookies, show: shown, person: person, plain: plain, onScreen: onScreen);
          Telemetry.log('check', {'src': id, 'host': url.host, 'ms': took.elapsedMilliseconds, 'shown': shown, 'passed': got != null, if (got != null) 'agent': got.userAgent});
          if (got != null) checkPassed(id, url.host);
          return got;
        } catch (e) {
          Telemetry.log('check', {'src': id, 'host': url.host, 'ms': took.elapsedMilliseconds, 'shown': shown, 'passed': false, 'error': '$e'});
          rethrow;
        }
      },
      onCheckAgain: (host) => hurryCheck?.call(host),
      onBrowserRun: (r) async {
        final run = browserRun;
        if (run == null) {
          throw StateError(tr('{host} needs a web page to run in, and Hon has none on this device', {'host': r.url.host}));
        }
        final src = sources[id];
        if (src is! ExtensionSource) return run(r, cookie: '', owner: '', plain: plain);
        // A page given a sign-in gets a profile of its own, so no other extension's page sees it.
        return run(r, cookie: src.ext.cookieHeader(r.url), owner: src.ext.sendsSignIn(r.url) ? id : '', plain: plain);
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
      if (signedIn) onLetIn(id);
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
    repos.removeWhere((r) => address(r.url) == address(url));
    _save();
    notifyListeners();
  }

  /// From [repo], or an update when [entry] is already installed from it ([sameSource]). An
  /// update that reaches further installs only if [ask] agrees; false when it didn't. Over a copy
  /// from elsewhere it throws [OtherSource], unless [replace], which drops that copy's sign-in first.
  Future<bool> install(RepoEntry entry, Repo repo, {bool replace = false, AskOk? ask}) async =>
      await _reaching(ask, (ok) => _installEntry(entry, repo, replace: replace, approved: ok)) == null;

  /// Runs [run] with the OKs given so far. Each time it needs one more it [ask]s, and runs
  /// again once the user agrees: a themed site can need one for its theme and one of its own.
  /// Returns what it still waits for, or null once it ran.
  static Future<NeedsOk?> _reaching(AskOk? ask, Future<void> Function(List<NeedsOk> ok) run) async {
    final ok = <NeedsOk>[];
    while (true) {
      try {
        await run(ok);
        return null;
      } on NeedsOk catch (w) {
        if (ask == null || !await ask(w)) return w;
        ok.add(w);
      }
    }
  }

  Future<void> _installEntry(RepoEntry entry, Repo repo, {bool replace = false, List<NeedsOk> approved = const []}) async {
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
      if (same) _checkUpdate(entry.id, entry.name, from: have.version, to: '${d.manifest['version']}', [(have.manifest, checkHonManifest(d.manifest))], approved);
      if (have != null && !same) await _forget(entry.id, have.manifest);
      await _install(d.bytes, repo: url, keys: _keysOf(repo), checked: true, update: same);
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
  /// started again with the new code. Throws [NeedsOk] when that needs an OK
  /// none in [approved] covers.
  Future<void> _ensureTheme(RepoTheme t, Repo repo, {List<NeedsOk> approved = const []}) async {
    _checkTheme(t, repo);
    final have = themes[t.id];
    if (have != null && !_newer(t.version, have.version, have.skipped)) return;
    final d = await repoClient(net).downloadTheme(t);
    final version = d.manifest['version'] as String, next = await _manifestsOn(t.id, d.code);
    _checkUpdate(t.id, '${d.manifest['name'] ?? t.name}',
        from: have?.version ?? version, to: version, [for (final MapEntry(:key, :value) in next.entries) (installed[key]!.manifest, value)], approved);
    final previous = have == null ? null : await _keepTheme(have);
    await _useTheme(InstalledTheme(t.id, version, d.sha256, d.manifest, repo: repo.url.toString(), keys: _keysOf(repo), previous: previous), d.bytes, d.code, next);
  }

  /// What each site on [theme] says of itself with [code] as the theme's; one the code can't make
  /// is left out, with why in [errors].
  Future<Map<String, Map<String, Object?>>> _manifestsOn(String theme, String code) async {
    final next = <String, Map<String, Object?>>{};
    for (final i in [...installed.values.where((i) => i.theme == theme)]) {
      try {
        next[i.id] = checkHonManifest(await Extension.readThemedManifest(code, i.siteConfig));
      } on ExtensionException catch (e) {
        errors[i.id] = e.message;
      }
    }
    return next;
  }

  /// [t] takes its theme's place, and its sites start again with it, as [next] has them.
  Future<void> _useTheme(InstalledTheme t, Uint8List bytes, String code, Map<String, Map<String, Object?>> next) async {
    await _replace(_themeFile(t.id), bytes);
    _themeCode[t.id] = code;
    themes[t.id] = t;
    held.remove(t.id);
    _save();
    for (final MapEntry(:key, :value) in next.entries) {
      if (installed[key] case final i?) {
        i.manifest = value;
        await _activate(i);
      }
    }
    notifyListeners();
  }

  static Future<void> _replace(File f, Uint8List bytes) async {
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(f.path);
  }

  // --- The version before

  File _before(File f) => File(p.join(dir.path, 'previous', p.relative(f.path, from: dir.path)));

  static bool _newer(String version, String have, String? skipped) =>
      compareVersions(version, have) > 0 && (skipped == null || compareVersions(version, skipped) > 0);

  static Future<void> _delete(Iterable<File> files) async {
    for (final f in files) {
      try {
        await f.delete();
      } on FileSystemException {
        // Already gone.
      }
    }
  }

  List<File> _filesOf(String id) => [_file(id, packed: true), _file(id, packed: false)];

  /// Puts [i]'s version aside, in place of the one kept until now.
  Future<PreviousVersion?> _keep(Installed i) async {
    await _delete(_filesOf(i.id).map(_before));
    if (i.theme == null) {
      final honx = _file(i.id, packed: true), f = await honx.exists() ? honx : _file(i.id, packed: false);
      // Its file went missing: there's nothing to go back to.
      if (!await f.exists()) return null;
      await _replace(_before(f), await f.readAsBytes());
    }
    return PreviousVersion(i.version, i.sha256, i.manifest, theme: i.theme, config: i.config);
  }

  Future<PreviousVersion?> _keepTheme(InstalledTheme t) async {
    final f = _themeFile(t.id);
    if (!await f.exists()) return null;
    await _replace(_before(f), await f.readAsBytes());
    return PreviousVersion(t.version, t.sha256, t.manifest);
  }

  /// A file kept for [was], or null when it's not the one that was put aside.
  static Future<Uint8List?> _kept(File f, PreviousVersion was) async {
    try {
      final bytes = await f.readAsBytes();
      return '${sha256.convert(bytes)}' == was.sha256 ? bytes : null;
    } on FileSystemException {
      return null;
    }
  }

  static Never _notKept(String version) => throw ExtensionException(ExtensionException.load, tr("Version {version} isn't on this device any more", {'version': version}));

  /// What the user goes back from isn't offered again; going forward again is.
  static String? _skips(String left, String to) => compareVersions(to, left) < 0 ? left : null;

  /// To the version before the last update, keeping the sign-in, settings and stored data; again,
  /// to the one just left.
  Future<void> goBack(String id) async {
    final i = installed[id], was = i?.previous;
    if (i == null || was == null) return;
    final manifest = was.theme == null ? was.manifest : await _siteManifest(was.theme!, {...?was.config, ...i.overrides});
    (File, Uint8List)? file;
    if (was.theme == null) {
      for (final f in _filesOf(id)) {
        if (await _kept(_before(f), was) case final bytes?) file = (f, bytes);
      }
      if (file == null) _notKept(was.version);
    }
    final now = await _keep(i);
    if (file case (final f, final bytes)?) await _replace(f, bytes);
    await _delete(_filesOf(id).where((f) => f.path != file?.$1.path));
    i
      ..skipped = _skips(i.version, was.version)
      ..version = was.version
      ..sha256 = was.sha256
      ..manifest = manifest
      ..theme = was.theme
      ..config = was.config
      ..previous = now;
    held.remove(id);
    _save();
    await _activate(i);
    notifyListeners();
  }

  /// As [goBack], for a theme and every site on it.
  Future<void> goBackTheme(String id) async {
    final t = themes[id], was = t?.previous;
    if (t == null || was == null) return;
    final bytes = await _kept(_before(_themeFile(id)), was);
    if (bytes == null) _notKept(was.version);
    final code = utf8.decode(bytes), next = await _manifestsOn(id, code), now = await _keepTheme(t);
    await _useTheme(InstalledTheme(id, was.version, was.sha256, was.manifest, repo: t.repo, keys: t.keys, previous: now, skipped: _skips(t.version, was.version)), bytes, code, next);
  }

  /// For a user's own site on a theme a repo lists but nothing installed uses yet.
  Future<void> installTheme(RepoTheme t, Repo repo) => _ensureTheme(t, repo);

  Future<Map<String, Object?>> _siteManifest(String theme, Map<String, Object?> config) async =>
      checkHonManifest(await Extension.readThemedManifest(await _readTheme(theme), config));

  /// Config keys a user may not change: they name the site and its version.
  static const _fixed = {'id', 'version'};

  /// With [check], an update: throws [NeedsOk] when it needs an OK none in [approved]
  /// covers.
  Future<String> _installSite(String theme, Map<String, Object?> config,
      {String? repo, List<String> keys = const [], List<NeedsOk> approved = const [], bool check = false}) async {
    final id = config['id'] as String;
    final old = installed[id];
    final overrides = {...?old?.overrides}..removeWhere((k, _) => _fixed.contains(k));
    final manifest = await _siteManifest(theme, {...config, ...overrides});
    if (check && old != null) _checkUpdate(id, '${manifest['name'] ?? id}', from: old.version, to: '${config['version']}', [(old.manifest, manifest)], approved);
    await dir.create(recursive: true);
    final (:previous, :skipped) = await _history(old, '${config['version']}', update: check);
    // The same site as one file, from before.
    await _delete(_filesOf(id));
    final i = installed[id] = Installed(id, config['version'] as String, sha256.convert(utf8.encode(jsonEncode(config))).toString(), manifest,
        repo: repo,
        keys: keys,
        settings: old?.settings,
        append: old?.append ?? '',
        filters: old?.filters,
        checks: old?.checks,
        theme: theme,
        config: config,
        overrides: overrides,
        previous: previous,
        skipped: skipped);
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
      {String? repo, List<String> keys = const [], String? dev, bool checked = false, bool update = false, bool replace = false, String? reload}) async {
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
    final old = installed[id];
    final (:previous, :skipped) = await _history(old, manifest['version'] as String, update: update);
    await _replace(_file(id, packed: package.packed), bytes);
    await _delete([_file(id, packed: !package.packed)]);
    final i = installed[id] = Installed(id, manifest['version'] as String, sha256.convert(bytes).toString(), manifest,
        repo: repo, keys: keys, dev: dev, settings: old?.settings, append: old?.append ?? '', filters: old?.filters, previous: previous, skipped: skipped);
    _save();
    await _activate(i, package);
    notifyListeners();
    return id;
  }

  /// The version before [version] takes [old]'s place, and what it skips. Only an [update] has one:
  /// other code in its place, or a developer's reload, doesn't.
  Future<({PreviousVersion? previous, String? skipped})> _history(Installed? old, String version, {required bool update}) async {
    if (old == null || !update) return (previous: null, skipped: null);
    if (old.version == version) return (previous: old.previous, skipped: old.skipped);
    return (previous: await _keep(old), skipped: null);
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
    await _delete([..._filesOf(id), if (unused) ...[_themeFile(theme), _before(_themeFile(theme))]]);
    _save();
    notifyListeners();
  }

  /// Newest versions only. Repos that fail are skipped and listed in [failed]. An extension or
  /// theme updates only from an index signed by the keys it came with (any repo serving it), or
  /// from the same unsigned repo while it's added; one from a file never updates by itself.
  /// [only]: one repo, by its link; what the others last gave stays.
  Future<List<ExtensionUpdate>> updates({Map<String, String>? failed, String? only}) async {
    final best = <String, ExtensionUpdate>{};
    final newThemes = <String, ThemeUpdate>{};
    bool stays(String repo) => only != null && repo != only;
    _conversions.removeWhere((u) => !stays(u.repo));
    final read = <Repo>[], missed = [...repos.where((r) => stays(r.url))];
    for (final r in [...repos.where((r) => !stays(r.url))]) {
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
        if (have == null || !_newer(t.version, have.version, have.skipped)) continue;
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
        if (c <= 0 || !_newer(e.version, i.version, i.skipped)) continue;
        final had = best[e.id];
        if (had == null || compareVersions(e.version, had.entry.version) > 0) best[e.id] = (installed: i, entry: e, repo: r.url);
      }
    }
    _markUnlisted(read, missed);
    themeUpdates = [...newThemes.values, for (final u in themeUpdates) if (stays(u.repo) && !newThemes.containsKey(u.installed.id)) u];
    return [...best.values, for (final u in available) if (stays(u.repo) && !best.containsKey(u.installed.id)) u];
  }

  /// What the added repos offer, as the last check read them.
  List<({RepoEntry entry, Repo repo})> get listed => [for (final r in _fetched.values) for (final e in r.extensions) (entry: e, repo: r)];

  /// Repos as the last check read them, by link.
  final _fetched = <String, Repo>{};
  final _conversions = <ExtensionUpdate>[];

  /// An update that needs an OK installs only if [ask] agrees; until then it waits in
  /// [held] and this is false.
  Future<bool> update(ExtensionUpdate u, {AskOk? ask}) async {
    final repo = _fetched[u.repo];
    if (repo == null) throw RepoException(RepoException.network, tr('Check for updates again first'));
    final wider = await _reaching(ask, (ok) => _installEntry(u.entry, repo, approved: ok));
    if (wider == null) available.removeWhere((x) => x.installed.id == u.installed.id);
    return _settled(u.installed.id, wider, asked: ask != null);
  }

  /// Keeps [wider] in [held] for the user, or clears what [id] waited for once it's in.
  bool _settled(String id, NeedsOk? wider, {required bool asked}) {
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

  /// Updates waiting for the user's OK, by extension or theme id.
  final held = <String, NeedsOk>{};
  final _refused = <String, NeedsOk>{};

  /// Whether the user was asked about [wider] since the start and kept what they have.
  bool refused(NeedsOk wider) => _refused[wider.id]?.covers(wider) ?? false;

  /// Whether [id]'s update waits for the user: its own, or its theme's.
  bool waitsForOk(String id) => held.containsKey(id) || held.containsKey(installed[id]?.theme);

  /// Newer themes from the last check.
  List<ThemeUpdate> themeUpdates = [];
  List<ThemeUpdate> get pendingThemes => [
        for (final u in themeUpdates)
          if (themes[u.installed.id] case final t? when _newer(u.theme.version, t.version, t.skipped)) u,
      ];

  /// As [update], for a theme.
  Future<bool> updateTheme(ThemeUpdate u, {AskOk? ask}) async {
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
          if (installed[u.installed.id] case final i? when i.dev == null && _newer(u.entry.version, i.version, i.skipped)) u,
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

  /// When each repo was last asked because one of its sources broke.
  final _askedFor = <String, DateTime>{};

  /// [id]'s site gave something its code can't work with, or nothing: its repo may have a newer
  /// version. Asked at most once an hour, and again after five minutes when the repo didn't answer.
  Future<void> lookForFix(String id) async {
    final i = installed[id];
    if (i == null || i.dev != null || updateMode == 'off' || checking) return;
    final from = i.repo ?? themes[i.theme]?.repo;
    if (from == null || !repos.any((r) => r.url == from)) return;
    final now = DateTime.now();
    bool recent(DateTime? at) => at != null && !at.isAfter(now) && now.difference(at) < const Duration(hours: 1);
    if (recent(lastChecked) || recent(_askedFor[from])) return;
    _askedFor[from] = now;
    if (!await checkUpdates(only: from)) _askedFor[from] = now.subtract(const Duration(minutes: 55));
  }

  /// With 'auto', installs what it finds. [only] as for [updates]. Whether every repo asked answered.
  Future<bool> checkUpdates({bool manual = false, String? only}) async {
    if (checking) return false;
    checking = true;
    notifyListeners();
    final failed = <String, String>{};
    try {
      available = await updates(failed: failed, only: only);
      if (only == null) {
        checkFailed = failed;
        lastChecked = DateTime.now();
        _save();
      }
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
    return failed.isEmpty;
  }

  /// Everything that needs no OK first; then, with [ask], each update that does,
  /// asking once per extension or theme.
  Future<void> updateAll({bool auto = false, AskOk? ask}) async {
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
        Future<bool> once(NeedsOk w) async {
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

  // --- In a backup

  /// An address without a login someone put in it.
  static String address(String url) => Uri.tryParse(url)?.replace(userInfo: '').toString() ?? url;

  /// [i] for another device or a backup: what [bring] and [setUp] need.
  Map<String, Object?> described(Installed i) => {
        'id': i.id,
        'name': '${i.manifest['name'] ?? i.id}',
        'version': i.version,
        if (i.repo case final r?) 'repo': address(r),
        'keys': i.keys,
        'settings': {...i.settings}..removeWhere((k, _) => Extension.secretKeysOf(i.manifest).contains(k)),
        'append': i.append,
        'filters': i.filters,
        'overrides': i.overrides,
        // A site the user made on a theme: no repo lists it.
        if (i.repo == null && i.theme != null) ...{
          'theme': i.theme,
          'config': i.config,
          if (themes[i.theme] case final t?) 'themeFrom': {'repo': address(t.repo ?? ''), 'keys': t.keys},
        },
      };

  @override
  Map<String, Object?> backup() => {
        'repos': [for (final r in repos) {...r.toJson(), 'url': address(r.url)}],
        'installed': [for (final i in installed.values) described(i)..remove('themeFrom')],
        'themes': [for (final t in themes.values) {'id': t.id, 'name': t.name, 'repo': address(t.repo ?? ''), 'keys': t.keys}],
        'gone': _gone,
      };

  static Map<String, Object?> _map(Object? m) => m is Map ? m.cast() : const {};

  /// Adds a repo another device had. One already here keeps the keys it was added with.
  void trust(TrustedRepo r) {
    if (repos.any((x) => address(x.url) == address(r.url))) return;
    repos.add(r);
    _save();
    notifyListeners();
  }

  /// Gives an installed extension the settings of [x] ([described]), or with [add] only those not
  /// set here.
  void setUp(Map x, {required bool add}) {
    final i = installed[x['id']]!, append = '${x['append'] ?? ''}';
    setSettings(i.id, {..._map(x['settings']), if (add) ...i.settings});
    if (!add || i.append.isEmpty) setAppend(i.id, append);
    i.filters = {..._map(x['filters']), if (add) ...i.filters};
    sources[i.id]?.defaultFilters = i.filters;
    _save();
  }

  /// Installs [x] ([described]) from the repo it came from, or another its keys signed, as the last
  /// [updates] read them, and sets it up. Null once it's in, or why it isn't. [failed]: the repos
  /// that check couldn't read.
  Future<String?> bring(Map x, {Map? theme, required Map<String, String> failed}) async {
    final id = x['id'] as String;
    try {
      if (!await (x['theme'] is String ? _restoreSite(x, theme ?? _map(x['themeFrom'])) : _restoreListed(x))) {
        if (x['theme'] is! String && x['repo'] == null) return tr('It came from a file');
        return failed.isEmpty ? tr('No repo has it') : failed.entries.map((e) => '${e.key}: ${e.value}').join('\n');
      }
      setUp(x, add: false);
      final overrides = _map(x['overrides']);
      if (overrides.isNotEmpty) await setSiteOverrides(id, overrides);
      return null;
    } on RepoException catch (e) {
      return e.message;
    } on ExtensionException catch (e) {
      return e.message;
    } on Exception catch (e) {
      return '$e';
    }
  }

  @override
  Future<List<NotInstalled>> restore(Map<String, dynamic> j, {required bool add, void Function(int done, int all)? progress}) async {
    List<Map> list(String k) => [for (final x in j[k] is List ? j[k] as List : const []) if (x is Map) x];
    list('repos').map(TrustedRepo.fromJson).forEach(trust);
    final wanted = [for (final x in list('installed')) if (x['id'] is String) x];
    nameMissing({
      for (final e in _map(j['gone']).entries) e.key: '${e.value}',
      for (final x in wanted) if (!installed.containsKey(x['id'])) x['id'] as String: '${x['name'] ?? x['id']}',
    });
    for (final x in wanted) {
      // The site's address stays as it is here: a sign-in goes to it.
      if (installed.containsKey(x['id'])) setUp(x, add: add);
    }
    final missing = [for (final x in wanted) if (!installed.containsKey(x['id'])) x], out = <NotInstalled>[];
    if (missing.isEmpty) return out;
    progress?.call(0, missing.length);
    final failed = <String, String>{};
    await updates(failed: failed);
    final themesWanted = {for (final t in list('themes')) t['id']: t};
    for (final (n, x) in missing.indexed) {
      final why = await bring(x, theme: themesWanted[x['theme']], failed: failed);
      if (why != null) out.add((name: '${x['name'] ?? x['id']}', why: why));
      progress?.call(n + 1, missing.length);
    }
    return out;
  }

  /// From the repo it came from, or another its keys signed; false when none lists it.
  Future<bool> _restoreListed(Map x) async {
    for (final (:entry, :repo) in listed) {
      if (entry.id != x['id'] || !_vouches(_strings(x['keys']), x['repo'] as String?, repo, repo.url.toString())) continue;
      return install(entry, repo);
    }
    return false;
  }

  /// A site the user made, on [theme].
  Future<bool> _restoreSite(Map x, Map? theme) async {
    final id = x['theme'] as String;
    if (!themes.containsKey(id)) {
      final from = [
        for (final r in _fetched.values)
          for (final t in r.themes)
            if (t.id == id && _vouches(_strings(theme?['keys']), theme?['repo'] as String?, r, r.url.toString())) (t, r),
      ].firstOrNull;
      if (from == null) return false;
      await installTheme(from.$1, from.$2);
    }
    await addSite(id, (x['config'] as Map).cast());
    return true;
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
    if (src != null && src.signedIn) onLetIn(id);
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
    _answers.close();
    super.dispose();
  }
}
