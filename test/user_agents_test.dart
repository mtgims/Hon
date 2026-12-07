import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/store.dart';
import 'package:hon/core/user_agents.dart';

void main() {
  test('versions follow the browsers’ release schedules', () {
    expect(chromeVersion(DateTime.utc(2025, 1, 14)), 132);
    expect(chromeVersion(DateTime.utc(2025, 2, 11)), 133);
    expect(chromeVersion(DateTime.utc(2026, 12, 7)), 156);
    expect(firefoxVersion(DateTime.utc(2025, 1, 7)), 134);
    expect(firefoxVersion(DateTime.utc(2026, 12, 7)), 158);
    expect(safariVersion(DateTime.utc(2025, 10, 1)), 26);
    expect(safariVersion(DateTime.utc(2026, 9, 1)), 26);
    expect(safariVersion(DateTime.utc(2026, 12, 7)), 27);
    expect(chromeVersion(DateTime.utc(2020)), 132, reason: 'a clock in the past never goes below the anchor');
  });

  test('every browser has a real-looking User-Agent', () {
    final at = DateTime.utc(2026, 12, 7);
    expect(browserAgent('chrome-win', now: at),
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/156.0.0.0 Safari/537.36');
    expect(browserAgent('firefox-linux', now: at), 'Mozilla/5.0 (X11; Linux x86_64; rv:158.0) Gecko/20100101 Firefox/158.0');
    expect(browserAgent('safari-mac', now: at), contains('Version/27.0 Safari/605.1.15'));
    expect(browserAgent('edge-win', now: at), endsWith('Edg/156.0.0.0'));
    final all = {for (final b in browserChoices.keys) browserAgent(b, now: at)};
    expect(all, hasLength(browserChoices.length));
    for (final a in all) {
      expect(a, startsWith('Mozilla/5.0 ('));
      expect(a, isNot(contains('Hon')));
    }
  });

  test('draws spread over every browser, and a reroll always changes it', () {
    final r = Random(1);
    final seen = <String, int>{};
    for (var i = 0; i < 4000; i++) {
      seen.update(pickBrowser(random: r), (n) => n + 1, ifAbsent: () => 1);
    }
    expect(seen.keys.toSet(), browserChoices.keys.toSet());
    expect(seen['chrome-win']!, greaterThan(seen['chrome-linux']!));
    for (final b in browserChoices.keys) {
      for (var i = 0; i < 50; i++) {
        expect(pickBrowser(not: b, random: r), isNot(b));
      }
    }
  });

  test('an install keeps its browser across restarts until the user asks for another', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    var s = Settings(JsonFile('${d.path}/s.json'));
    await s.load();
    expect(s.s('net.browser'), '');
    s.ensureBrowser();
    final mine = s.s('net.browser');
    expect(browserChoices, contains(mine));
    await s.flush();

    s = Settings(JsonFile('${d.path}/s.json'));
    await s.load();
    s.ensureBrowser();
    expect(s.s('net.browser'), mine);

    expect(s.isDefault('net.browser'), isTrue, reason: 'the drawn one shows no reset arrow');

    final other = browserChoices.keys.firstWhere((b) => b != mine);
    s.set('net.browser', other);
    expect(s.isDefault('net.browser'), isFalse);
    s.set('net.browser', null); // Reset to default
    s.ensureBrowser();
    expect(s.s('net.browser'), mine, reason: 'a reset goes back to the drawn one');

    s.set('net.browser', 'reroll');
    s.ensureBrowser(before: mine);
    final drawn = s.s('net.browser');
    expect(browserChoices, contains(drawn));
    expect(drawn, isNot(mine));
    expect(s.isDefault('net.browser'), isTrue);
  });

  test('Hon and its extensions send the install’s browser; a typed User-Agent wins', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    final app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    final s = app.settings, mine = s.s('net.browser');
    expect(browserChoices, contains(mine));
    expect(app.net.userAgent, browserAgent(mine));
    expect(app.extensions.net.userAgent, browserAgent(mine));

    s.set('net.browser', 'reroll'); // what Settings › Network offers
    await Future<void>.delayed(Duration.zero);
    expect(s.s('net.browser'), isNot(mine));
    expect(browserChoices, contains(s.s('net.browser')));
    expect(app.net.userAgent, browserAgent(s.s('net.browser')));

    s.set('net.ua', 'Mine/1.0');
    s.set('ext.ua', 'Theirs/2.0');
    expect(app.net.userAgent, 'Mine/1.0');
    expect(app.extensions.net.userAgent, 'Theirs/2.0');
  });
}
