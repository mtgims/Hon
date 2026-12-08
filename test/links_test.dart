import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/links.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/extensions_screen.dart';
import 'package:material_ui/material_ui.dart';

const _codec = StandardMethodCodec();

Future<void> start(WidgetTester t, {String? initial}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('hon/links'), (c) async => c.method == 'initial' ? initial : null);
  addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('hon/links'), null));
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', 'touch')
    ..set('ui.style', 'material')
    ..set('theme.animations', false);
  await t.pumpWidget(const ReaderApp());
  await t.pump();
}

/// What Android, iOS, macOS, Linux and Windows do with a link while Hon runs.
Future<void> platformOpens(WidgetTester t, String link) async {
  await t.binding.defaultBinaryMessenger.handlePlatformMessage('hon/links', _codec.encodeMethodCall(MethodCall('open', link)), (_) {});
}

Future<void> settle(WidgetTester t, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump();
  }
  // Not pumpAndSettle: a repo page keeps a spinner going while it loads.
  await t.pump(const Duration(milliseconds: 500));
}

Future<void> end(WidgetTester t) async {
  expect(t.takeException(), isNull);
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(minutes: 3));
}

void main() {
  test('only hon://add-repo links to an HTTPS repo are taken', () {
    const index = 'https://raw.githubusercontent.com/someone/exts/main/site/index.json';
    expect(repoFromLink('hon://add-repo?url=${Uri.encodeQueryComponent(index)}'), Uri.parse(index));
    expect(repoFromLink(' HON://add-repo?url=$index '), Uri.parse(index));
    expect(repoFromLink('hon://add-repo?url=http://example.org/index.json'), isNull);
    expect(repoFromLink('hon://add-repo?url=file:///home/x/index.json'), isNull);
    expect(repoFromLink('hon://add-repo'), isNull);
    expect(repoFromLink('hon://install?url=$index'), isNull);
    expect(repoFromLink('https://add-repo?url=$index'), isNull);
    expect(linksIn(['--verbose', 'hon://add-repo?url=x', 'Hon:other']), ['hon://add-repo?url=x', 'Hon:other']);
  });

  testWidgets('a link opened while Hon runs reaches the repo, and one it does not know is said so', (t) async {
    await start(t);
    await platformOpens(t, 'hon://add-repo?url=https://repo.invalid/index.json');
    await settle(t, () => find.byType(SnackBar).evaluate().isNotEmpty);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text("Hon can't open this link"), findsNothing);
    expect(app.extensions.repos, isEmpty);

    await platformOpens(t, 'hon://something-else');
    await settle(t, () => find.text("Hon can't open this link").evaluate().isNotEmpty);
    expect(find.text("Hon can't open this link"), findsOneWidget);
    await end(t);
  });

  testWidgets('the link Hon was started with is opened', (t) async {
    await start(t, initial: 'hon://elsewhere');
    await settle(t, () => find.text("Hon can't open this link").evaluate().isNotEmpty);
    expect(find.text("Hon can't open this link"), findsOneWidget);
    await end(t);
  });

  testWidgets('a repo from a link is added only once confirmed, and opens when already added', (t) async {
    await start(t);
    late String url;
    await t.runAsync(() async {
      final repo = Directory('${app.extensions.dir.path}/../repo')..createSync(recursive: true);
      File('${repo.path}/index.json').writeAsStringSync(jsonEncode({'name': 'Test repo', 'extensions': []}));
      url = repo.uri.resolve('index.json').toString();
    });
    BuildContext ctx() => t.element(find.byType(Scaffold).first);

    addRepo(ctx(), url);
    await settle(t, () => find.text('Add Test repo?').evaluate().isNotEmpty);
    await t.tap(find.text('Cancel'));
    await t.pump(const Duration(seconds: 1));
    expect(app.extensions.repos, isEmpty);

    addRepo(ctx(), url);
    await settle(t, () => find.text('Add Test repo?').evaluate().isNotEmpty);
    await t.tap(find.widgetWithText(FilledButton, 'Add'));
    await settle(t, () => find.byType(RepoPage).evaluate().isNotEmpty);
    expect(app.extensions.repos.single.name, 'Test repo');
    expect(find.byType(RepoPage), findsOneWidget);

    await t.pageBack();
    await t.pump(const Duration(seconds: 1));
    addRepo(ctx(), url);
    await settle(t, () => find.byType(RepoPage).evaluate().isNotEmpty);
    expect(find.text('Add Test repo?'), findsNothing);
    expect(find.byType(RepoPage), findsOneWidget);
    await end(t);
  });
}
