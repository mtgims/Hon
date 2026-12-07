import 'dart:math';

/// Real desktop browsers Hon can pass as. Each install draws one, so sites can't block Hon by
/// one User-Agent, and nobody's is rare enough to tell them apart. Desktop only: extensions
/// read sites' desktop pages.
const browserChoices = {
  'chrome-win': 'Chrome on Windows',
  'chrome-mac': 'Chrome on macOS',
  'chrome-linux': 'Chrome on Linux',
  'edge-win': 'Edge on Windows',
  'firefox-win': 'Firefox on Windows',
  'firefox-mac': 'Firefox on macOS',
  'firefox-linux': 'Firefox on Linux',
  'safari-mac': 'Safari on macOS',
};

// Roughly how common each is, so the draw looks like real traffic.
const _weights = {
  'chrome-win': 40,
  'chrome-mac': 12,
  'chrome-linux': 4,
  'edge-win': 14,
  'firefox-win': 9,
  'firefox-mac': 3,
  'firefox-linux': 4,
  'safari-mac': 14,
};

/// A browser at random, never [not] (a reroll always changes it).
String pickBrowser({String? not, Random? random}) {
  final r = random ?? Random.secure();
  final pool = {for (final e in _weights.entries) if (e.key != not) e.key: e.value};
  var n = r.nextInt(pool.values.fold(0, (a, b) => a + b));
  for (final e in pool.entries) {
    if ((n -= e.value) < 0) return e.key;
  }
  return pool.keys.first;
}

// Chrome and Firefox ship a new major version every four weeks; Safari's follows macOS each
// September. Anchors: Chrome 132 on 2025-01-14, Firefox 134 on 2025-01-07, Safari 26 on
// 2025-09-15.
int _every4Weeks(int major, DateTime since, DateTime now) => major + max(0, now.difference(since).inDays ~/ 28);
int chromeVersion(DateTime now) => _every4Weeks(132, DateTime.utc(2025, 1, 14), now);
int firefoxVersion(DateTime now) => _every4Weeks(134, DateTime.utc(2025, 1, 7), now);
int safariVersion(DateTime now) => max(26, now.year - 2000 + (now.isBefore(DateTime.utc(now.year, 9, 15)) ? 0 : 1));

/// The User-Agent of [browser] (a key of [browserChoices]) as it is at [now].
String browserAgent(String browser, {DateTime? now}) {
  final t = (now ?? DateTime.now()).toUtc();
  final c = chromeVersion(t), f = firefoxVersion(t), s = safariVersion(t);
  const webkit = 'AppleWebKit/537.36 (KHTML, like Gecko)';
  return switch (browser) {
    'chrome-mac' => 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) $webkit Chrome/$c.0.0.0 Safari/537.36',
    'chrome-linux' => 'Mozilla/5.0 (X11; Linux x86_64) $webkit Chrome/$c.0.0.0 Safari/537.36',
    'edge-win' => 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) $webkit Chrome/$c.0.0.0 Safari/537.36 Edg/$c.0.0.0',
    'firefox-win' => 'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:$f.0) Gecko/20100101 Firefox/$f.0',
    'firefox-mac' => 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:$f.0) Gecko/20100101 Firefox/$f.0',
    'firefox-linux' => 'Mozilla/5.0 (X11; Linux x86_64; rv:$f.0) Gecko/20100101 Firefox/$f.0',
    'safari-mac' => 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/$s.0 Safari/605.1.15',
    _ => 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) $webkit Chrome/$c.0.0.0 Safari/537.36',
  };
}
