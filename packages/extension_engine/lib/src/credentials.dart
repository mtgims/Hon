import 'dart:convert';
import 'dart:math';

/// What an extension may sign in with, and where it may send it. Scripts never see the
/// values: they get placeholders, which the network side swaps for the real thing only in
/// requests over HTTPS to [hosts] (or their subdomains). Sendable to the worker isolate.
class Credentials {
  /// Random per extension instance, so a script cannot guess another instance's placeholders.
  final String nonce;
  final List<String> hosts;

  /// The values of the manifest's password settings, in manifest order ('' when unset).
  final List<String> values;

  /// Names of the cookies that hold the sign-in, as the manifest's `login.cookies` lists them.
  /// Only those set for [hosts] count.
  final List<String> loginCookies;

  Credentials({required this.nonce, this.hosts = const [], this.values = const [], this.loginCookies = const []});

  static String newNonce() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(36).toRadixString(36)).join();
  }

  late final _pattern = RegExp('__secret_${nonce}_(c?)(\\d+)__');

  String placeholder(int i) => '__secret_${nonce}_${i}__';
  String cookiePlaceholder(int i) => '__secret_${nonce}_c${i}__';

  bool covers(String host) => listed(hosts, host);

  /// Whether [host] is one of [list] or a subdomain of one.
  static bool listed(List<String> list, String host) {
    final h = host.toLowerCase();
    return list.any((d) => h == d || (!_isIp(h) && h.endsWith('.$d')));
  }

  /// Whether a request to [uri] may carry secrets.
  bool allows(Uri uri) => uri.isScheme('https') && covers(uri.host);

  bool isLoginCookie(String name, String domain) => loginCookies.contains(name) && covers(domain);

  bool mentions(String s) => nonce.isNotEmpty && s.contains('__secret_${nonce}_');

  /// [s] with every placeholder replaced: password settings from [values], sign-in cookies
  /// through [cookie]. Missing values become ''. [encode] percent-encodes them for a URL.
  String fill(String s, String? Function(String name) cookie, {bool encode = false}) {
    if (!mentions(s)) return s;
    return s.replaceAllMapped(_pattern, (m) {
      final i = int.parse(m[2]!);
      final v = m[1]!.isEmpty ? values.elementAtOrNull(i) : (i < loginCookies.length ? cookie(loginCookies[i]) : null);
      return encode ? Uri.encodeComponent(v ?? '') : (v ?? '');
    });
  }

  /// [s] with the given secret values (raw, or percent, HTML or JSON escaped) put back as
  /// placeholders, for what goes back to the script.
  String mask(String s, Iterable<(String value, String placeholder)> secrets) {
    for (final (v, p) in secrets) {
      if (v.length < 4) continue;
      final json = jsonEncode(v);
      for (final form in {v, Uri.encodeComponent(v), Uri.encodeQueryComponent(v), htmlEscape.convert(v), json.substring(1, json.length - 1)}) {
        s = s.replaceAll(form, p);
      }
    }
    return s;
  }

  static bool _isIp(String h) => RegExp(r'^[\d.]+$').hasMatch(h) || h.contains(':');
}
