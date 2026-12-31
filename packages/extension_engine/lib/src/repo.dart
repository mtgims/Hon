import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'ed25519.dart';
import 'extension.dart';
import 'net.dart';
import 'package.dart';
import 'transport.dart';

class RepoException implements Exception {
  final String code;
  final String message;
  RepoException(this.code, this.message);

  static const network = 'network',
      badIndex = 'badIndex',
      badSignature = 'badSignature',
      keyChanged = 'keyChanged',
      unsigned = 'unsigned',
      badUrl = 'badUrl',
      hashMismatch = 'hashMismatch',
      badExtension = 'badExtension';

  @override
  String toString() => message;
}

/// [entry] is the raw JSON, for fields an app defines.
class RepoEntry {
  final String id, name, version;
  final String? description;
  final Uri url;

  /// Hex SHA-256 of the file; always set in a signed repo.
  final String? sha256;
  final Map<String, Object?> entry;

  /// The theme it is a site of, and its config, when the index gives both and lists the theme.
  /// [url] is then the same site as one file, for apps without themes.
  final String? theme;
  final Map<String, Object?>? config;
  RepoEntry(this.id, this.name, this.version, this.description, this.url, this.sha256, this.entry, {this.theme, this.config});
}

/// Code many sites share; each site is a config (see [Extension.themedCode]).
class RepoTheme {
  final String id, name, version;
  final Uri url;
  final String? sha256;
  final Map<String, Object?> entry;
  RepoTheme(this.id, this.name, this.version, this.url, this.sha256, this.entry);

  /// The theme's own fields for a new site, from the index.
  List<Map<String, Object?>> get fields => [for (final f in (entry['fields'] as List?) ?? const []) if (f is Map) f.cast()];
}

class Repo {
  final Uri url;
  final String name;

  /// Public keys (base64, raw Ed25519) the index says may sign it; one of them did. Empty for an
  /// unsigned repo. Pin them when the user adds the repo.
  final List<String> keys;

  /// The key that signed this index: one of [keys], or a pinned key the index no longer lists
  /// (the last index an old key signs when replacing it). Null for an unsigned repo.
  final String? signer;
  final List<RepoEntry> extensions;
  final List<RepoTheme> themes;
  Repo(this.url, this.name, this.keys, this.extensions, {this.themes = const [], this.signer});

  bool get signed => keys.isNotEmpty;
}

class DownloadedTheme {
  final Uint8List bytes;
  final Map<String, Object?> manifest;
  final String sha256;
  DownloadedTheme(this.bytes, this.manifest, this.sha256);

  String get code => utf8.decode(bytes);
}

/// The checked file (`.js` or `.honx`), what it holds, and its manifest.
class DownloadedExtension {
  final Uint8List bytes;
  final ExtensionPackage package;
  final Map<String, Object?> manifest;
  final String sha256;
  DownloadedExtension(this.bytes, this.package, this.manifest, this.sha256);

  String get code => package.code;
}

/// Reads `index.json` and, when signed, `index.json.sig` beside it (base64 Ed25519 signature of
/// the index's exact bytes).
///
/// Trust works like SSH: show a new repo's key fingerprint, pin [Repo.keys] when the user adds
/// it, and pass them as `pinned` on every later fetch. After that only an index signed by a
/// pinned key is accepted, so whoever runs the web host can't swap the code. A signed index may
/// list new keys; pin those once accepted (that's how keys are replaced). Unsigned repos work
/// too, but the app should say what that means.
class RepoClient {
  final NetConfig net;
  final int maxIndex, maxFile;

  /// Where the last index of each signed repo stays, so one whose signature is still the same isn't
  /// downloaded again. Only for pinned keys, which check it each time as if it had just come.
  final Directory? kept;
  RepoClient({this.net = const NetConfig(), this.maxIndex = 2 << 20, this.maxFile = 8 << 20, this.kept});

  File _keptOf(Uri index) => File('${kept!.path}/${sha256.convert(utf8.encode('$index'))}.json');

  /// The kept index of [index], if one of [pinned] signed it with [sig].
  Future<Uint8List?> _still(Uri index, Uint8List sig, List<String> pinned) async {
    try {
      final f = _keptOf(index);
      if (!await f.exists() || await f.length() > maxIndex) return null;
      final bytes = await f.readAsBytes();
      return pinned.any((k) => _verify(k, bytes, sig)) ? bytes : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> _keep(Uri index, Uint8List bytes) async {
    final f = _keptOf(index), part = File('${f.path}.part');
    try {
      await kept!.create(recursive: true);
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(f.path);
    } on FileSystemException {
      // It is downloaded again next time.
    }
  }

  /// [url] is the index, or the folder holding `index.json`.
  Future<Repo> fetch(String url, {List<String>? pinned}) async {
    final indexUrl = indexUri(url);
    Uint8List? sig;
    try {
      sig = base64.decode(utf8.decode(await _get(indexUrl.replace(path: '${indexUrl.path}.sig'), 4096)).trim());
    } on RepoException catch (e) {
      if (e.code != 'missing') rethrow;
    } on FormatException {
      throw RepoException(RepoException.badSignature, 'The repo signature is unreadable');
    }
    final keeps = kept != null && !indexUrl.isScheme('file') && sig != null && pinned != null && pinned.isNotEmpty;
    final still = keeps ? await _still(indexUrl, sig, pinned) : null;
    final bytes = still ?? await _get(indexUrl, maxIndex);

    final Map<String, Object?> j;
    try {
      j = (jsonDecode(utf8.decode(bytes)) as Map).cast();
    } catch (_) {
      throw RepoException(RepoException.badIndex, 'The repo index is not valid JSON');
    }
    final keys = [for (final k in (j['keys'] as List?) ?? const []) '$k'];
    String? signer;
    if (sig == null) {
      if (pinned != null && pinned.isNotEmpty) {
        throw RepoException(RepoException.unsigned, 'This repo was signed and now is not, so it was not used');
      }
      if (keys.isNotEmpty) throw RepoException(RepoException.badSignature, 'The repo lists keys but has no index.json.sig');
    } else {
      final trusted = pinned != null && pinned.isNotEmpty ? pinned : keys;
      if (keys.isEmpty) throw RepoException(RepoException.badIndex, 'A signed repo must list its keys');
      signer = trusted.where((k) => _verify(k, bytes, sig!)).firstOrNull;
      if (signer == null) {
        throw pinned != null && pinned.isNotEmpty
            ? RepoException(RepoException.keyChanged, 'This repo is no longer signed by the key you trusted, so it was not used')
            : RepoException(RepoException.badSignature, 'The repo signature does not match its keys');
      }
    }

    final hash = RegExp(r'^[0-9a-fA-F]{64}$');
    final themes = <RepoTheme>[];
    for (final t in (j['themes'] as List?) ?? const []) {
      if (t is! Map) continue;
      final m = t.cast<String, Object?>();
      final id = m['id'], version = m['version'], file = m['url'], h = m['sha256'];
      if (id is! String || version is! String || file is! String) {
        throw RepoException(RepoException.badIndex, 'Every theme in the index needs id, version and url');
      }
      if (sig != null && (h is! String || !hash.hasMatch(h))) throw RepoException(RepoException.badIndex, 'A signed repo must give the sha256 of theme $id');
      final themeUrl = indexUrl.resolve(file);
      _checkUrl(themeUrl, from: indexUrl);
      themes.add(RepoTheme(id, '${m['name'] ?? id}', version, themeUrl, (h as String?)?.toLowerCase(), m));
    }
    final themeIds = {for (final t in themes) t.id};
    final entries = <RepoEntry>[];
    for (final e in (j['extensions'] as List?) ?? const []) {
      if (e is! Map) continue;
      final m = e.cast<String, Object?>();
      final id = m['id'], version = m['version'], file = m['url'], h0 = m['sha256'];
      if (id is! String || version is! String || file is! String) {
        throw RepoException(RepoException.badIndex, 'Every extension in the index needs id, version and url');
      }
      if (sig != null && (h0 is! String || !hash.hasMatch(h0))) {
        throw RepoException(RepoException.badIndex, 'A signed repo must give the sha256 of $id');
      }
      final fileUrl = indexUrl.resolve(file);
      _checkUrl(fileUrl, from: indexUrl);
      // A site whose theme isn't listed, or whose config disagrees with the entry, is used as a file.
      final theme = m['theme'], config = m['config'];
      final themed = theme is String && themeIds.contains(theme) && config is Map && config['id'] == id && config['version'] == version;
      entries.add(RepoEntry(id, '${m['name'] ?? id}', version, m['description'] as String?, fileUrl,
          (h0 as String?)?.toLowerCase(), m,
          theme: themed ? theme : null,
          config: themed ? {...config.cast<String, Object?>(), if (!config.containsKey('icon') && m['icon'] is String) 'icon': m['icon']} : null));
    }
    if (keeps && still == null) await _keep(indexUrl, bytes);
    return Repo(indexUrl, '${j['name'] ?? indexUrl.host}', sig == null ? const [] : keys, entries, themes: themes, signer: signer);
  }

  /// Checks the hash, and that the manifest has the id and version the index promised.
  Future<DownloadedExtension> download(RepoEntry entry) async {
    final bytes = await _get(entry.url, maxFile);
    final hash = sha256.convert(bytes).toString();
    if (entry.sha256 != null && hash != entry.sha256) {
      throw RepoException(RepoException.hashMismatch, '${entry.name} does not match the repo index, so it was not installed');
    }
    final ExtensionPackage package;
    final Map<String, Object?> manifest;
    try {
      package = ExtensionPackage.fromBytes(bytes);
      manifest = await package.readManifest();
    } on ExtensionException catch (e) {
      throw RepoException(RepoException.badExtension, e.message);
    }
    if (manifest['id'] != entry.id || manifest['version'] != entry.version) {
      throw RepoException(RepoException.badExtension,
          '${entry.name} is ${manifest['id']} ${manifest['version']}, but the index says ${entry.id} ${entry.version}');
    }
    return DownloadedExtension(bytes, package, manifest, hash);
  }

  /// Checks the hash, and that the theme has the id and version the index promised.
  Future<DownloadedTheme> downloadTheme(RepoTheme theme) async {
    final bytes = await _get(theme.url, maxFile);
    final hash = sha256.convert(bytes).toString();
    if (theme.sha256 != null && hash != theme.sha256) {
      throw RepoException(RepoException.hashMismatch, '${theme.name} does not match the repo index, so it was not installed');
    }
    final Map<String, Object?> manifest;
    try {
      manifest = await Extension.readThemeManifest(utf8.decode(bytes));
    } on FormatException {
      throw RepoException(RepoException.badExtension, '${theme.name} is not text');
    } on ExtensionException catch (e) {
      throw RepoException(RepoException.badExtension, e.message);
    }
    if (manifest['id'] != theme.id || manifest['version'] != theme.version) {
      throw RepoException(RepoException.badExtension,
          '${theme.name} is ${manifest['id']} ${manifest['version']}, but the index says ${theme.id} ${theme.version}');
    }
    return DownloadedTheme(bytes, manifest, hash);
  }

  static Uri indexUri(String url) {
    var u = Uri.tryParse(url.trim());
    if (u == null || !u.hasScheme) throw RepoException(RepoException.badUrl, 'Not a link: $url');
    if (!u.path.endsWith('.json')) u = u.replace(path: '${u.path.endsWith('/') ? u.path : '${u.path}/'}index.json');
    _checkUrl(u);
    return u;
  }

  /// HTTPS, plain HTTP to this device (development), or a file when the index is one.
  static void _checkUrl(Uri u, {Uri? from}) {
    final local = const {'localhost', '127.0.0.1', '::1', '[::1]'}.contains(u.host);
    final ok = u.isScheme('https') || (u.isScheme('http') && local) || (u.isScheme('file') && (from == null || from.isScheme('file')));
    if (!ok) throw RepoException(RepoException.badUrl, 'Repos must use https: $u');
  }

  Future<Uint8List> _get(Uri u, int max) async {
    if (u.isScheme('file')) {
      final f = File.fromUri(u);
      if (!await f.exists()) throw RepoException('missing', 'Not found: $u');
      if (await f.length() > max) throw RepoException(RepoException.badIndex, '$u is too large');
      return f.readAsBytes();
    }
    final t = DartTransport(proxy: net.proxy, trustedCertificates: net.trustedCertificates);
    try {
      final (_, res) = await sendFollowing(t, 'GET', u, (_) => {'user-agent': net.userAgent}, timeout: const Duration(seconds: 30));
      if (res.status == 404) {
        await res.drain();
        throw RepoException('missing', 'Not found: $u');
      }
      if (res.status != 200) {
        await res.drain();
        throw RepoException(RepoException.network, '${u.host} answered ${res.status} for $u');
      }
      return await res.readAll(max, stall: const Duration(seconds: 30));
    } on TransportException catch (e) {
      if (e.code == 'tooLarge') throw RepoException(RepoException.badIndex, '$u is too large');
      throw RepoException(RepoException.network, 'Could not download $u: ${e.message}');
    } finally {
      t.close();
    }
  }

  static bool _verify(String key, List<int> message, List<int> sig) {
    try {
      return ed25519Verify(base64.decode(key), message, sig);
    } on FormatException {
      return false;
    }
  }
}

/// For the user to compare: `ab12 cd34 …`.
String keyFingerprint(String key) {
  final hex = sha256.convert(base64.decode(key)).toString().substring(0, 24);
  return [for (var i = 0; i < hex.length; i += 4) hex.substring(i, i + 4)].join(' ');
}

final _semVer = RegExp(r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)'
    r'(?:-((?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*)(?:\.(?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*))*))?'
    r'(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$');

/// semver.org 2.0.0.
bool isSemVer(String v) => _semVer.hasMatch(v);

/// SemVer precedence: `1.2.0-beta.2` < `1.2.0-beta.10` < `1.2.0`; `+build` is ignored.
int compareVersions(String a, String b) {
  (List<int>, List<String>) parts(String v) {
    v = v.split('+').first;
    final dash = v.indexOf('-');
    final core = dash < 0 ? v : v.substring(0, dash);
    final nums = [for (final p in core.split('.')) int.tryParse(p) ?? 0];
    while (nums.length < 3) {
      nums.add(0);
    }
    return (nums, dash < 0 ? const [] : v.substring(dash + 1).split('.'));
  }

  final (na, pa) = parts(a);
  final (nb, pb) = parts(b);
  for (var i = 0; i < 3; i++) {
    if (na[i] != nb[i]) return na[i].compareTo(nb[i]);
  }
  if (pa.isEmpty || pb.isEmpty) return pa.isEmpty == pb.isEmpty ? 0 : (pa.isEmpty ? 1 : -1);
  for (var i = 0; i < pa.length && i < pb.length; i++) {
    final x = int.tryParse(pa[i]), y = int.tryParse(pb[i]);
    final c = x != null && y != null
        ? x.compareTo(y)
        : x != null
            ? -1
            : y != null
                ? 1
                : pa[i].compareTo(pb[i]);
    if (c != 0) return c;
  }
  return pa.length.compareTo(pb.length);
}
