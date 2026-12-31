import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/extensions/extensions.dart' show Installed;
import 'package:hon/ui/extensions_screen.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/ui/extension_look.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:hon/ui/shell.dart';
import 'package:hon/extensions/web_pages.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:material_ui/material_ui.dart';

import 'fake_web_pages.dart';
import 'support/fonts.dart';
import 'package:hon/ui/navigation.dart';

const code = r'''
var extension = {
  manifest: {
    id: 'example.site', name: 'Example', version: '1.0.0', api: 1, description: 'A made-up site',
    icon: 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    languages: ['en', 'ja'], sorts: [{ key: 'new', label: 'New' }, { key: 'top', label: 'Top' }],
    hosts: ['example.com'],
    login: { url: 'https://example.com/login', cookies: ['sid', 'uid'] },
    settings: [
      { key: 'apiKey', type: 'password', label: 'API key', help: 'From your account page' },
      { key: 'lang', type: 'select', label: 'Language', default: 'en', options: [{ value: 'en', label: 'English' }, { value: 'ja', label: 'Japanese' }] },
      { key: 'kinds', type: 'multiselect', label: 'Kinds', default: ['a'], options: [{ value: 'a', label: 'A' }, { value: 'b', label: 'B' }] },
      { key: 'hd', type: 'toggle', label: 'Large images', default: true },
      { key: 'per', type: 'number', label: 'Per page', default: 25 },
      { key: 'mirror', type: 'text', label: 'Mirror' },
    ],
    filters: [
      { key: 'stars', type: 'select', label: 'Minimum rating', default: '0', options: [{ value: '0', label: 'Any rating' }, { value: '4', label: '4 stars' }] },
      { key: 'cats', type: 'multiselect', label: 'Categories', default: ['m'], options: [{ value: 'm', label: 'Manga' }, { value: 'd', label: 'Doujinshi' }] },
      { key: 'gone', type: 'toggle', label: 'Removed ones' },
    ],
  },
  async search() { return { items: [] }; },
  async item(id) { return { id: id, title: id }; },
};
''';

Future<void> start(WidgetTester t, Size size, {String layout = 'desktop', String style = 'auto'}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    await app.extensions.installCode(code);
  });
  app.settings
    ..set('ui.layout', layout)
    ..set('ui.style', style)
    ..set('theme.motion', 'off');
}

Future<void> openExtension(WidgetTester t) async {
  await t.pumpWidget(const ReaderApp());
  await t.pump();
  openSettings('Extensions');
  await t.pumpAndSettle();
  expect(find.text('Installed'), findsOneWidget);
  expect(find.text('example.com · 1.0.0 · Not signed in'), findsOneWidget);
  expect(find.byType(ExtensionIcon), findsOneWidget);
  await t.tap(find.text('Example'));
  await t.pumpAndSettle();
  expect(find.text('example.com · Version 1.0.0 · Installed from a file'), findsOneWidget);
  final mid = t.view.physicalSize.center(Offset.zero) / t.view.devicePixelRatio;
  for (final s in ['Search Example', 'Open site', 'Account', 'Paste cookies…', 'Settings', 'API key', 'English', 'Large images', 'Always add to searches', 'Default filters', 'Any rating', 'Removed ones', 'Checkup', 'Connects to', 'Gets your sign-in', 'Uninstall…']) {
    for (var i = 0; i < 20 && find.text(s).evaluate().isEmpty; i++) {
      await t.dragFrom(mid, const Offset(0, -200));
      await t.pump();
    }
    expect(find.text(s), findsWidgets, reason: s);
  }
  expect(t.takeException(), isNull);
}

void main() {
  for (final size in const [Size(1400, 860), Size(940, 1040), Size(640, 700)]) {
    testWidgets('desktop at ${size.width.toInt()}px', (t) async {
      await start(t, size);
      await openExtension(t);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final (name, size, style) in const [
    ('phone', Size(390, 844), 'material'),
    ('iPhone', Size(390, 844), 'ios'),
    ('tablet', Size(1024, 768), 'auto'),
  ]) {
    testWidgets('touch: $name', (t) async {
      await start(t, size, layout: 'touch', style: style);
      await openExtension(t);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final (name, size, layout, style) in const [
    ('desktop 1400', Size(1400, 860), 'desktop', 'auto'),
    ('desktop 640', Size(640, 700), 'desktop', 'auto'),
    ('phone', Size(390, 844), 'touch', 'material'),
    ('iPhone', Size(390, 844), 'touch', 'ios'),
    ('tablet', Size(1024, 768), 'touch', 'auto'),
  ]) {
    testWidgets('a newer version in a repo is told about and updated from the list ($name)', (t) async {
      await start(t, size, layout: layout, style: style);
      app.settings.set('ext.updates', 'notify');
      await t.runAsync(() async {
        final repo = Directory('${app.extensions.dir.path}/../repo')..createSync(recursive: true);
        File('${repo.path}/index.json').writeAsStringSync(jsonEncode({
          'name': 'Test repo',
          'extensions': [{'id': 'example.site', 'name': 'Example', 'version': '1.0.0', 'url': 'example.js'}],
        }));
        File('${repo.path}/example.js').writeAsStringSync(code);
        final r = await app.extensions.preview(repo.uri.toString());
        app.extensions.addRepo(r);
        // [start] installed it as code, which a repo doesn't update.
        await app.extensions.install(r.extensions.single, r, replace: true);
        File('${repo.path}/example.js').writeAsStringSync(code.replaceFirst("version: '1.0.0'", "version: '1.1.0'"));
        File('${repo.path}/index.json').writeAsStringSync(jsonEncode({
          'name': 'Test repo',
          'extensions': [{'id': 'example.site', 'name': 'Example', 'version': '1.1.0', 'url': 'example.js'}],
        }));
      });
      await t.pumpWidget(const ReaderApp());
      await t.pump();
      await t.runAsync(() => app.extensions.checkUpdates());
      await t.pump();
      expect(find.text('Example 1.1.0 is out'), findsOneWidget, reason: 'the notice');
      expect(sectionBadge('extensions'), '1');

      openSettings('Extensions');
      await t.pumpAndSettle();
      expect(find.text('1 update'), findsOneWidget);
      expect(find.text('Update all'), findsOneWidget);
      expect(find.textContaining('Version 1.1.0 is out'), findsOneWidget);
      await t.ensureVisible(find.widgetWithText(FilledButton, 'Update'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Update'));
      for (var i = 0; i < 50 && app.extensions.installed['example.site']!.version != '1.1.0'; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      await t.pumpAndSettle();
      expect(app.extensions.installed['example.site']!.version, '1.1.0');
      expect(app.extensions.installed['example.site']!.repo, app.extensions.repos.single.url);
      expect(find.text('Up to date'), findsOneWidget);
      // The repo: its icons, where it is and what came from it, not its whole address.
      await t.scrollUntilVisible(find.text('Test repo'), 200, scrollable: find.byType(Scrollable).last);
      expect(find.text('On this device · 1 installed'), findsOneWidget);
      expect(find.byTooltip('Not signed'), findsOneWidget);
      expect(find.textContaining('file:'), findsNothing);
      await t.pump(const Duration(seconds: 7)); // the update notice covers it on phones
      await t.pumpAndSettle();
      await t.tap(find.text('Test repo'));
      for (var i = 0; i < 20 && find.text('Copy link').evaluate().isEmpty; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
      expect(find.text('On this device · 1 extension · 1 installed'), findsOneWidget);
      expect(find.textContaining('Not signed:'), findsOneWidget);
      expect(find.text('Remove repo…'), findsOneWidget);
      expect(find.text('1.1.0 · Installed · 2 languages'), findsOneWidget);
      expect(sectionBadge('extensions'), '');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      // Past the start-up check (just checked: it does nothing) and the extension's idle timer.
      await t.pump(const Duration(minutes: 3));
    });
  }

  Future<void> waitFor(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    await t.pumpAndSettle();
  }

  /// A repo beside the app's data with Example at [version], [extra] hosts added to what it fetches.
  Future<Directory> exampleRepo(String version, {List<String> extra = const []}) async {
    final repo = Directory('${app.extensions.dir.path}/../repo')..createSync(recursive: true);
    final js = code.replaceFirst("version: '1.0.0'", "version: '$version'").replaceFirst("hosts: ['example.com'],", "hosts: ['example.com'], fetchHosts: ${jsonEncode(extra)},");
    File('${repo.path}/example.js').writeAsStringSync(js);
    File('${repo.path}/index.json').writeAsStringSync(jsonEncode({
      'name': 'Test repo',
      'extensions': [{'id': 'example.site', 'name': 'Example', 'version': version, 'url': 'example.js'}],
    }));
    return repo;
  }

  testWidgets('hundreds of installed extensions: only the rows on screen are built, and scrolling reaches the last', (t) async {
    await start(t, const Size(390, 844), layout: 'touch', style: 'material');
    for (var i = 0; i < 200; i++) {
      final id = 'site${i.toString().padLeft(3, '0')}';
      app.extensions.installed[id] = Installed(id, '1.0.0', '', {'name': 'Site ${i.toString().padLeft(3, '0')}', 'site': 'https://$id.example/'});
    }
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    openSettings('Extensions');
    await t.pumpAndSettle();
    expect(find.text('Installed'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Site \d+$'), skipOffstage: false).evaluate().length, lessThan(30));
    await t.scrollUntilVisible(find.text('Check all'), 600, scrollable: find.byType(Scrollable).last);
    expect(find.text('Site 199'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Site \d+$'), skipOffstage: false).evaluate().length, lessThan(30));
  });

  testWidgets('a wide window has repos and updates beside the installed ones, which can be searched', (t) async {
    await start(t, const Size(1400, 860));
    for (var i = 0; i < 60; i++) {
      final id = 'site${i.toString().padLeft(3, '0')}';
      app.extensions.installed[id] = Installed(id, '1.0.0', '', {'name': 'Site ${i.toString().padLeft(3, '0')}', 'site': 'https://$id.example/'});
    }
    app.settings.nav = ['library', 'extensions', 'settings'];
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    nav.go('extensions');
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('Repos')).dx, greaterThan(t.getTopRight(find.text('Site 000')).dx));
    expect(find.text('Check now').hitTestable(), findsOneWidget);
    expect(find.text('Repos'), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'Search extensions'), '042');
    await t.pumpAndSettle();
    expect(find.text('Site 042'), findsOneWidget);
    expect(find.text('Site 000'), findsNothing);
    await t.enterText(find.widgetWithText(TextField, '042'), 'zzz');
    await t.pumpAndSettle();
    expect(find.text('Nothing found'), findsOneWidget);
    expect(t.takeException(), isNull);

    t.view.physicalSize = const Size(1900, 1000);
    openSettings('Extensions');
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('Repos').hitTestable()).dy, closeTo(t.getTopLeft(find.text('Installed').hitTestable()).dy, 12));
    expect(t.takeException(), isNull);
  });

  testWidgets("a repo page offers another source's copy only as a replacement, which drops the sign-in", (t) async {
    await start(t, const Size(390, 844), layout: 'touch', style: 'material');
    late String url;
    await t.runAsync(() async {
      await app.extensions.setSecret('example.site', 'apiKey', 'k-12345');
      final r = await app.extensions.preview((await exampleRepo('1.1.0')).uri.toString());
      app.extensions.addRepo(r);
      url = r.url.toString();
      await app.extensions.checkUpdates(manual: true);
    });
    expect(app.extensions.pending, isEmpty, reason: 'not an update either');
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    Navigator.of(t.element(find.byType(Scaffold).first)).push(MaterialPageRoute<void>(builder: (_) => RepoPage(url)));
    await waitFor(t, () => find.text('Example').evaluate().isNotEmpty);
    expect(find.textContaining('1.0.0 installed from elsewhere'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Update'), findsNothing);
    expect(find.textContaining('Update 1'), findsNothing, reason: 'not counted among the updates');

    await t.tap(find.widgetWithText(OutlinedButton, 'Replace'));
    await t.pumpAndSettle();
    expect(find.text('Replace Example?'), findsOneWidget);
    expect(find.text('Its sign-in and saved data are removed.'), findsOneWidget);
    await t.tap(find.widgetWithText(TextButton, 'Cancel'));
    await t.pumpAndSettle();
    expect(app.extensions.installed['example.site']!.version, '1.0.0');
    expect(app.extensions.hasSecret('example.site', 'apiKey'), isTrue);

    await t.tap(find.widgetWithText(OutlinedButton, 'Replace'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Replace'));
    await waitFor(t, () => app.extensions.installed['example.site']!.version == '1.1.0');
    expect(app.extensions.installed['example.site']!.version, '1.1.0');
    expect(app.extensions.hasSecret('example.site', 'apiKey'), isFalse);
    expect(app.extensions.installed['example.site']!.repo, url);
  await t.pump(const Duration(seconds: 6)); // the shell's first check, already done
  });

  testWidgets('with adult content hidden, a repo leaves out adult-only extensions until asked', (t) async {
    await start(t, const Size(1400, 900));
    late String url;
    await t.runAsync(() async {
      final repo = await exampleRepo('1.0.0');
      File('${repo.path}/index.json').writeAsStringSync(jsonEncode({
        'name': 'Test repo',
        'extensions': [
          {'id': 'example.site', 'name': 'Example', 'version': '1.0.0', 'url': 'example.js', 'adult': true},
          {'id': 'adults.site', 'name': 'Adults', 'version': '1.0.0', 'url': 'adults.js', 'adult': true},
          {'id': 'plain.site', 'name': 'Plain', 'version': '1.0.0', 'url': 'plain.js'},
        ],
      }));
      final r = await app.extensions.preview(repo.uri.toString());
      app.extensions.addRepo(r);
      url = r.url.toString();
    });
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    Navigator.of(t.element(find.byType(Scaffold).first)).push(MaterialPageRoute<void>(builder: (_) => RepoPage(url)));
    await waitFor(t, () => find.text('Plain').evaluate().isNotEmpty);
    expect(find.text('Adults'), findsOneWidget, reason: 'nothing is hidden until the user asks');

    app.settings.set('bl.adult', 'hide');
    await t.pumpAndSettle();
    expect(find.text('Adults'), findsNothing);
    expect(find.text('Example'), findsWidgets, reason: 'an installed one stays');
    expect(find.text('Install 1 more'), findsOneWidget, reason: 'installing all takes only those listed');
    await t.tap(find.text('1 adult extension hidden · Show'));
    await t.pumpAndSettle();
    expect(find.text('Adults'), findsOneWidget);
    await t.pump(const Duration(seconds: 6));
  });

  testWidgets('an update that reaches further waits, names the new hosts, and is kept or taken', (t) async {
    await start(t, const Size(1400, 900));
    await t.runAsync(() async {
      final r = await app.extensions.preview((await exampleRepo('1.0.0')).uri.toString());
      app.extensions.addRepo(r);
      await app.extensions.install(r.extensions.single, r, replace: true);
      await app.extensions.setSecret('example.site', 'apiKey', 'k-12345');
      await exampleRepo('1.1.0', extra: ['collect.example']);
      await app.extensions.checkUpdates();
    });
    expect(app.extensions.installed['example.site']!.version, '1.0.0', reason: 'held, though updates install by themselves');
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    openSettings('Extensions');
    await t.pumpAndSettle();
    expect(find.textContaining('Needs your OK'), findsOneWidget);

    await t.tap(find.widgetWithText(FilledButton, 'Update'));
    await waitFor(t, () => find.text('Update Example?').evaluate().isNotEmpty);
    expect(find.text('It would also connect to collect.example.'), findsOneWidget);
    await t.tap(find.widgetWithText(TextButton, 'Keep current'));
    await t.pumpAndSettle();
    expect(app.extensions.installed['example.site']!.version, '1.0.0');

    await t.tap(find.widgetWithText(FilledButton, 'Update'));
    await waitFor(t, () => find.text('Update Example?').evaluate().isNotEmpty);
    await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(FilledButton, 'Update')));
    await waitFor(t, () => app.extensions.installed['example.site']!.version == '1.1.0');
    expect(app.extensions.installed['example.site']!.version, '1.1.0');
    expect(app.extensions.hasSecret('example.site', 'apiKey'), isTrue);
    expect(find.textContaining('Needs your OK'), findsNothing);
    await t.pump(const Duration(seconds: 6));
  });

  /// Example (reaching [extra] too) and Plain at [version], both in one repo.
  Future<Directory> pairRepo(String version, {List<String> extra = const []}) async {
    final repo = await exampleRepo(version, extra: extra);
    File('${repo.path}/plain.js').writeAsStringSync('''
var extension = {
  manifest: { id: 'plain.site', name: 'Plain', version: '$version', api: 1, languages: ['en'], hosts: ['plain.example'] },
  async search() { return { items: [] }; },
  async item(id) { return { id: id, title: id }; },
};
''');
    File('${repo.path}/index.json').writeAsStringSync(jsonEncode({
      'name': 'Test repo',
      'extensions': [
        {'id': 'example.site', 'name': 'Example', 'version': version, 'url': 'example.js'},
        {'id': 'plain.site', 'name': 'Plain', 'version': version, 'url': 'plain.js'},
      ],
    }));
    return repo;
  }

  /// Both installed from the repo at 1.0.0, then 1.1.0 out with Example reaching collect.example;
  /// updates only tell.
  Future<void> twoUpdates(WidgetTester t) async {
    app.settings.set('ext.updates', 'notify');
    await t.runAsync(() async {
      final r = await app.extensions.preview((await pairRepo('1.0.0')).uri.toString());
      app.extensions.addRepo(r);
      for (final e in r.extensions) {
        await app.extensions.install(e, r, replace: true);
      }
      await pairRepo('1.1.0', extra: ['collect.example']);
      await app.extensions.checkUpdates(manual: true);
    });
  }

  String version(String id) => app.extensions.installed[id]!.version;

  for (final (agree, button) in const [(true, 'Update'), (false, 'Keep current')]) {
    testWidgets('Update all installs the rest, then asks about the one that reaches further: $button', (t) async {
      await start(t, const Size(1400, 900));
      await twoUpdates(t);
      expect(app.extensions.pending, hasLength(2));
      await t.pumpWidget(const ReaderApp());
      await t.pump();
      openSettings('Extensions');
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Update all'));
      await waitFor(t, () => find.text('Update Example?').evaluate().isNotEmpty);
      expect(version('plain.site'), '1.1.0', reason: 'the rest went first');
      expect(find.text('It would also connect to collect.example.'), findsOneWidget);
      await t.tap(agree ? find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(FilledButton, 'Update')) : find.widgetWithText(TextButton, button));
      await waitFor(t, () => !agree || version('example.site') == '1.1.0');
      expect(version('example.site'), agree ? '1.1.0' : '1.0.0');
      expect(find.textContaining('Needs your OK'), agree ? findsNothing : findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing, reason: 'asked once');
      await t.pump(const Duration(seconds: 6));
    });
  }

  testWidgets("the notice's Update all asks about an update that reaches further", (t) async {
    await start(t, const Size(1400, 900));
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    await twoUpdates(t);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('2 extension updates'), findsOneWidget);
    await t.tap(find.widgetWithText(SnackBarAction, 'Update all'));
    await waitFor(t, () => find.text('Update Example?').evaluate().isNotEmpty);
    expect(version('plain.site'), '1.1.0');
    await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(FilledButton, 'Update')));
    await waitFor(t, () => version('example.site') == '1.1.0');
    expect(version('example.site'), '1.1.0');
    await t.pump(const Duration(seconds: 6));
  });

  testWidgets('a repo page installs and uninstalls everything in one language', (t) async {
    await start(t, const Size(390, 844), layout: 'touch', style: 'material');
    late String url;
    await t.runAsync(() async {
      await app.extensions.uninstall('example.site');
      final repo = Directory('${app.extensions.dir.path}/../repo')..createSync(recursive: true);
      String one(String id, String name, List<String> langs) => code
          .replaceFirst("id: 'example.site', name: 'Example'", "id: '$id', name: '$name'")
          .replaceFirst("languages: ['en', 'ja']", 'languages: ${jsonEncode(langs)}');
      final exts = [('en.site', 'Anglo', ['en']), ('es.site', 'Hispano', ['es']), ('es2.site', 'Ibero', ['es'])];
      for (final (id, name, langs) in exts) {
        File('${repo.path}/$id.js').writeAsStringSync(one(id, name, langs));
      }
      File('${repo.path}/index.json').writeAsStringSync(jsonEncode({
        'name': 'Test repo',
        'extensions': [
          for (final (id, name, langs) in exts) {'id': id, 'name': name, 'version': '1.0.0', 'url': '$id.js', 'languages': langs}
        ],
      }));
      final r = await app.extensions.preview(repo.uri.toString());
      app.extensions.addRepo(r);
      url = r.url.toString();
    });
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    Navigator.of(t.element(find.byType(Scaffold).first)).push(MaterialPageRoute<void>(builder: (_) => RepoPage(url)));
    Future<void> wait(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
      await t.pumpAndSettle();
    }

    await wait(() => find.text('All languages').evaluate().isNotEmpty);
    expect(find.text('Install all 3'), findsOneWidget);
    await t.tap(find.text('All languages'));
    await t.pumpAndSettle();
    expect(find.text('English (1)'), findsOneWidget);
    await t.tap(find.text('Spanish (2)'));
    await t.pumpAndSettle();
    expect(find.text('Anglo'), findsNothing);
    await t.tap(find.text('Install all 2'));
    await wait(() => app.extensions.installed.length == 2 && find.textContaining('Installing').evaluate().isEmpty);
    expect(app.extensions.installed.keys.toSet(), {'es.site', 'es2.site'});
    expect(find.text('Uninstall 2…'), findsOneWidget);

    await t.tap(find.text('Uninstall 2…'));
    await t.pumpAndSettle();
    expect(find.textContaining('Hispano and Ibero.'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Uninstall'));
    await wait(() => app.extensions.installed.isEmpty);
    expect(app.extensions.installed, isEmpty);
    expect(find.text('Install all 2'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 3));
  });

  testWidgets('an extension taken out of its repo is named, and uninstalled with the rest or by itself', (t) async {
    await start(t, const Size(390, 844), layout: 'touch', style: 'material');
    late String url;
    late Directory repo;
    void index(List<String> names) => File('${repo.path}/index.json').writeAsStringSync(jsonEncode({
          'name': 'Test repo',
          'extensions': [for (final n in names) {'id': '${n.toLowerCase()}.site', 'name': n, 'version': '1.0.0', 'url': '$n.js', 'languages': ['en']}],
        }));
    Future<void> installAll() async {
      index(['Kept', 'Gone']);
      final r = await app.extensions.preview(repo.uri.toString());
      app.extensions.addRepo(r);
      url = r.url.toString();
      for (final e in r.extensions) {
        await app.extensions.install(e, r);
      }
      index(['Kept']);
      await app.extensions.checkUpdates();
    }

    await t.runAsync(() async {
      await app.extensions.uninstall('example.site');
      repo = Directory('${app.extensions.dir.path}/../repo')..createSync(recursive: true);
      for (final n in ['Kept', 'Gone']) {
        File('${repo.path}/$n.js').writeAsStringSync(code.replaceFirst("id: 'example.site', name: 'Example'", "id: '${n.toLowerCase()}.site', name: '$n'"));
      }
      await installAll();
    });
    Future<void> wait(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
      await t.pumpAndSettle();
    }

    await t.pumpWidget(const ReaderApp());
    await t.pump();
    openSettings('Extensions');
    await t.pumpAndSettle();
    expect(find.textContaining('No longer in Test repo'), findsOneWidget);
    await t.tap(find.byTooltip('More').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Uninstall 1 no longer in its repo…'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Uninstall'));
    await wait(() => app.extensions.installed.length == 1);
    expect(app.extensions.installed.keys, ['kept.site']);

    await t.runAsync(installAll);
    await t.pumpAndSettle();
    Navigator.of(t.element(find.byType(Scaffold).first)).push(MaterialPageRoute<void>(builder: (_) => RepoPage(url)));
    await wait(() => find.text('No longer in this repo').evaluate().isNotEmpty);
    expect(find.text('Gone'), findsOneWidget);
    await t.tap(find.text('Uninstall 2…'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Uninstall'));
    await wait(() => app.extensions.installed.isEmpty);
    expect(app.extensions.installed, isEmpty);
    expect(find.text('No longer in this repo'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 3));
  });

  testWidgets('a repo of hundreds builds only the rows on screen, and scrolls to the last', (t) async {
    await start(t, const Size(390, 844), layout: 'touch', style: 'material');
    late String url;
    await t.runAsync(() async {
      final repo = Directory('${app.extensions.dir.path}/../big')..createSync(recursive: true);
      File('${repo.path}/index.json').writeAsStringSync(jsonEncode({
        'name': 'Big repo',
        'extensions': [
          for (var i = 0; i < 200; i++) {'id': 'site$i', 'name': 'Site $i', 'version': '1.0.0', 'url': 'site$i.js', 'languages': ['en']}
        ],
      }));
      url = (await app.extensions.preview(repo.uri.toString())).url.toString();
    });
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    Navigator.of(t.element(find.byType(Scaffold).first)).push(MaterialPageRoute<void>(builder: (_) => RepoPage(url)));
    for (var i = 0; i < 200 && find.text('Site 0').evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(find.text('Site 0'), findsOneWidget);
    expect(find.byType(ExtensionIcon).evaluate().length, lessThan(40));
    final mid = t.view.physicalSize.center(Offset.zero) / t.view.devicePixelRatio;
    for (var i = 0; i < 300 && find.text('Site 199').evaluate().isEmpty; i++) {
      await t.dragFrom(mid, const Offset(0, -400));
      await t.pump();
    }
    expect(find.text('Site 199'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 3));
  });

  test('a repo is named by where it lives, not its whole address', () {
    expect(repoPlace('https://raw.githubusercontent.com/someone/exts/main/site/index.json'), 'github.com/someone/exts');
    expect(repoPlace('https://gitlab.com/someone/exts/-/raw/main/index.json'), 'gitlab.com/someone/exts');
    expect(repoPlace('https://someone.github.io/exts/index.json'), 'someone.github.io/exts');
    expect(repoPlace('https://someone.github.io/index.json'), 'someone.github.io');
    expect(repoPlace('https://example.org/hon/index.json'), 'example.org');
    expect(repoPlace('file:///home/x/repo/index.json'), 'On this device');
  });

  for (final style in ['material', 'ios']) {
    testWidgets('a choice shows its value where a control goes, not as a link under the title ($style)', (t) async {
      await realFonts(t);
      await start(t, const Size(390, 844), layout: 'touch', style: style);
      await t.pumpWidget(const ReaderApp());
      await t.pump();
      openSettings('Extensions');
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Extension updates'));
      await t.pumpAndSettle();
      final title = t.getRect(find.text('Extension updates')), value = t.getRect(find.text('Install automatically'));
      expect(value.left, greaterThan(title.right), reason: 'beside the title');
      expect(value.top, lessThan(title.bottom), reason: 'on the same line');
      final color = t.widget<Text>(find.text('Install automatically')).style?.color;
      expect(color, isNot(Theme.of(t.element(find.text('Extension updates'))).colorScheme.primary));
      await t.tap(find.text('Install automatically'));
      await t.pumpAndSettle();
      // The list's heading is smaller and greyer than its options, never one of them.
      TextStyle shown(Finder f) => t.renderObject<RenderParagraph>(find.descendant(of: f, matching: find.byType(RichText))).text.style!;
      final heading = shown(find.text('Extension updates').last), option = shown(find.text('Only tell me').last);
      expect(heading.fontSize, lessThan(option.fontSize!));
      expect(heading.color, isNot(option.color));
      await t.tap(find.text('Only tell me').last);
      await t.pumpAndSettle();
      expect(app.settings.s('ext.updates'), 'notify');
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(minutes: 3));
    });
  }

  testWidgets('Search opens the extension in Search', (t) async {
    await start(t, const Size(1400, 860));
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    openSettings('Extensions');
    await t.pumpAndSettle();
    await t.tap(find.text('Example'));
    await t.pumpAndSettle();
    await t.tap(find.text('Search Example'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    // Its way in is the sidebar's box, so it needs no place in the bar.
    expect(nav.current, 'search');
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byType(SearchScreen), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('settings and the search text are saved where they belong', (t) async {
    await start(t, const Size(1400, 860));
    await openExtension(t);
    await t.ensureVisible(find.text('Large images'));
    await t.pumpAndSettle();
    await t.tap(find.text('Large images'));
    await t.pump();
    final hd = find.descendant(of: find.ancestor(of: find.text('Large images'), matching: find.byType(FieldRow)), matching: find.byType(Switch));
    await t.tap(hd);
    await t.pump();
    expect(app.extensions.installed['example.site']!.settings['hd'], false);
    final append = find.descendant(
        of: find.ancestor(of: find.text('Always add to searches'), matching: find.byType(FieldRow)), matching: find.byType(TextField));
    await t.enterText(append, 'language:english');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(app.extensions.installed['example.site']!.append, 'language:english');

    final gone = find.descendant(of: find.ancestor(of: find.text('Removed ones'), matching: find.byType(FieldRow)), matching: find.byType(Switch));
    await t.ensureVisible(gone);
    await t.pump();
    await t.tap(gone);
    await t.pump();
    expect(app.extensions.installed['example.site']!.filters, {'gone': true});
    expect(app.sources['example.site']!.defaultFilters, {'gone': true});
    final reset = find.descendant(
        of: find.ancestor(of: find.text('Default filters'), matching: find.byType(Section)), matching: find.widgetWithText(TextButton, 'Reset'));
    await t.ensureVisible(reset);
    await t.pump();
    await t.tap(reset);
    await t.pump();
    expect(app.extensions.installed['example.site']!.filters, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  for (final (name, size, layout, style) in const [
    ('desktop', Size(1400, 860), 'desktop', 'auto'),
    ('desktop', Size(640, 700), 'desktop', 'auto'),
    ('iPhone', Size(390, 844), 'touch', 'ios'),
  ]) {
    testWidgets('sign in inside Hon: $name ${size.width.toInt()}px', (t) async {
      Uri? opened;
      final pages = FakeWebPages(signedIn: (u) async {
        opened = u;
        return {
          'example.com': [
            {'name': 'sid', 'value': 'session-value-long-enough', 'domain': 'example.com', 'secure': true, 'maxAge': 3600},
            {'name': 'uid', 'value': '42', 'domain': 'example.com', 'secure': true, 'maxAge': 3600},
          ],
        };
      });
      await start(t, size, layout: layout, style: style);
      app.useWeb(pages);
      await openExtension(t);
      final mid = t.view.physicalSize.center(Offset.zero) / t.view.devicePixelRatio;
      for (var i = 0; i < 20 && find.text('Paste cookies instead').evaluate().isEmpty; i++) {
        await t.dragFrom(mid, const Offset(0, 200));
        await t.pump();
      }
      expect(find.text('Paste cookies instead'), findsOneWidget);
      for (var i = 0; i < 10 && t.getCenter(find.text('Sign in…')).dy < 120; i++) {
        await t.dragFrom(mid, const Offset(0, 150));
        await t.pump();
      }
      await t.tap(find.text('Sign in…'));
      await t.pumpAndSettle();
      expect(opened, Uri.parse('https://example.com/login'));
      final src = app.extensions.running.single;
      expect(src.signedIn, isTrue);
      expect(src.ext.cookieHeader(Uri.parse('https://example.com/x')), contains('uid=42'));
      expect(find.text('Sign in again'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 3)); // debounced keyring write
    });
  }

  testWidgets('an API key as the sign-in', (t) async {
    await start(t, const Size(1400, 860));
    await t.runAsync(() => app.extensions.installCode(r'''
var extension = {
  manifest: { id: 'key.site', name: 'Keyed', version: '1.0.0', api: 1, hosts: ['key.example'],
    settings: [{ key: 'apiKey', type: 'password', label: 'API key' }], login: { secrets: ['apiKey'] } },
  async search() { return { items: [] }; },
  async item(id) { return { id: id, title: id }; },
};
'''));
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    openSettings('Extensions');
    await t.pumpAndSettle();
    await t.tap(find.text('Keyed'));
    await t.pumpAndSettle();
    expect(find.text('Set your API key below'), findsOneWidget);
    expect(find.text('Paste cookies…'), findsNothing);
    await t.runAsync(() => app.extensions.setSecret('key.site', 'apiKey', 'abc'));
    await t.pumpAndSettle();
    expect(find.text('Signed in'), findsOneWidget);
    expect(app.sources['key.site']!.signedIn, isTrue);
    await t.tap(find.text('Sign out'));
    await t.pumpAndSettle();
    await t.tap(find.text('Sign out').last);
    await t.pumpAndSettle();
    expect(app.sources['key.site']!.signedIn, isFalse);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  for (final (name, size, layout, style, web) in const [
    ('desktop, no web view', Size(1400, 860), 'desktop', 'auto', false),
    ('iPhone', Size(390, 844), 'touch', 'ios', true),
  ]) {
    testWidgets('browser check section: $name', (t) async {
      Uri? opened;
      final pages = FakeWebPages(missing: web ? null : 'This needs WebKitGTK', checked: (u, _) async {
        opened = u;
        return (cookies: [{'name': 'cf_clearance', 'value': 'ok', 'domain': 'checked.example', 'secure': true, 'maxAge': 3600}], userAgent: 'Browser/1');
      });
      await start(t, size, layout: layout, style: style);
      app.useWeb(pages);
      await t.runAsync(() => app.extensions.installCode(r'''
var extension = {
  manifest: { id: 'checked.site', name: 'Checked', version: '1.0.0', api: 1, hosts: ['checked.example'], browserCheck: true },
  async search() { return { items: [] }; },
  async item(id) { return { id: id, title: id }; },
};
'''));
      await t.pumpWidget(const ReaderApp());
      await t.pump();
      openSettings('Extensions');
      await t.pumpAndSettle();
      await t.tap(find.text('Checked'));
      await t.pumpAndSettle();
      expect(find.text('Browser check'), findsOneWidget);
      expect(find.text('Not passed'), findsOneWidget);
      final ext = app.sources['checked.site']! as dynamic;
      if (web) {
        await t.tap(find.text('Pass it…'));
        await t.pumpAndSettle();
        expect(opened, Uri.parse('https://checked.example/'));
      } else {
        expect(find.text('Pass it…'), findsNothing);
        await t.tap(find.text('Paste…'));
        await t.pumpAndSettle();
        await t.enterText(find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)), 'cf_clearance=ok');
        await t.tap(find.text('Next'));
        await t.pumpAndSettle();
        await t.enterText(find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)), '"Browser/1"');
        await t.tap(find.text('Use cookies'));
        await t.pumpAndSettle();
      }
      expect(find.text('Passed for checked.example'), findsOneWidget);
      expect(ext.ext.agentFor(Uri.parse('https://checked.example/x')), 'Browser/1');
      expect(ext.ext.cookieHeader(Uri.parse('https://checked.example/x')), contains('cf_clearance=ok'));

      await t.tap(find.text('Forget'));
      await t.pumpAndSettle();
      expect(find.text('Not passed'), findsOneWidget);
      expect(ext.ext.agentFor(Uri.parse('https://checked.example/x')), isNull);
      expect(ext.ext.cookieHeader(Uri.parse('https://checked.example/x')), isNot(contains('cf_clearance')));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 3));
    });
  }

  test('web view cookies for the jar', () {
    PageCookie c(String domain, {String path = '/'}) => (name: 'sid', value: 'v', domain: domain, path: path);
    expect(jarCookie(c('.example.com'), 'example.com'),
        {'name': 'sid', 'value': 'v', 'domain': 'example.com', 'path': '/', 'secure': true, 'maxAge': 365 * 86400});
    expect(jarCookie(c(''), 'example.com', secure: false)['secure'], isFalse);
    // A parent domain is kept; anything else falls back to the host.
    expect(jarCookie(c('.example.com'), 'm.example.com')['domain'], 'example.com');
    expect(jarCookie(c('other.org'), 'example.com')['domain'], 'example.com');
    expect(jarCookie(c(''), 'example.com')['domain'], 'example.com');
    expect(jarCookie(c('example.com', path: ''), 'example.com')['path'], '/');
  });

  test('cookie paste', () {
    expect(parseCookiePaste('sid=abc; uid=12\nother = x y;bad;=v; sp ace=1'), {'sid': 'abc', 'uid': '12', 'other': 'x y'});
  });
}
