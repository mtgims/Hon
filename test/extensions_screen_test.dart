import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/desktop.dart';
import 'package:hon/ui/extensions_screen.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:material_ui/material_ui.dart';

const code = r'''
var extension = {
  manifest: {
    id: 'example.site', name: 'Example', version: '1.0.0', api: 1, description: 'A made-up site',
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
    settingsCategory.value = null;
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    await app.extensions.installCode(code);
  });
  app.settings
    ..set('ui.layout', layout)
    ..set('ui.style', style)
    ..set('theme.animations', false);
}

Future<void> openExtension(WidgetTester t) async {
  await t.pumpWidget(const ReaderApp());
  await t.pump();
  openSettings('Extensions');
  await t.pumpAndSettle();
  expect(find.text('Installed'), findsOneWidget);
  expect(find.textContaining('A made-up site'), findsOneWidget);
  expect(find.textContaining('Not signed in'), findsOneWidget);
  await t.tap(find.text('Example  1.0.0'));
  await t.pumpAndSettle();
  final mid = t.view.physicalSize.center(Offset.zero) / t.view.devicePixelRatio;
  for (final s in ['Account', 'Paste cookies…', 'Settings', 'API key', 'English', 'Large images', 'Always add to searches', 'Self-tests', 'Uninstall…']) {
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

  testWidgets('settings and the search text are saved where they belong', (t) async {
    await start(t, const Size(1400, 860));
    await openExtension(t);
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
    await t.pumpWidget(const SizedBox());
  });

  test('cookie paste', () {
    expect(parseCookiePaste('sid=abc; uid=12\nother = x y;bad;=v; sp ace=1'), {'sid': 'abc', 'uid': '12', 'other': 'x y'});
  });
}
