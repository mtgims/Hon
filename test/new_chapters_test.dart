import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/new_chapters_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hon/core/work.dart';
import 'package:hon/ui/navigation.dart';

class SeriesSource extends Source {
  var count = 3;
  @override
  String get id => 'site';
  @override
  String get name => 'Site';
  @override
  bool get signedIn => false;
  @override
  bool get hasFavorites => false;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => series(g.id, g.title, count);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Gallery series(String id, String title, int n) => Gallery(
    source: 'site',
    id: id,
    title: title,
    kind: 'series',
    chapters: [for (var i = 1; i <= n; i++) Chapter(id: '$i', title: '', number: i.toDouble(), pages: 4)]);

Future<SeriesSource> start(WidgetTester t, {String layout = 'touch', Size size = const Size(390, 844), String style = 'material'}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', layout)
    ..set('ui.style', style)
    ..set('theme.animations', false);
  return app.sources['site'] = SeriesSource();
}

void main() {
  for (final (layout, size, style) in const [
    ('desktop', Size(1400, 860), 'auto'),
    ('desktop', Size(640, 700), 'auto'),
    ('touch', Size(390, 844), 'material'),
    ('touch', Size(390, 844), 'ios'),
    ('touch', Size(1024, 1366), 'ios'),
  ]) {
    testWidgets('Check now finds new chapters and lists them under Today ($layout ${size.width.toInt()}px $style)', (t) async {
      final src = await start(t, layout: layout, size: size, style: style);
      await t.pumpWidget(const MaterialApp(home: NewChaptersScreen()));
      await t.pumpAndSettle();
      expect(find.text('No series in your library'), findsOneWidget);

      app.shelf.add(series('1', 'Alpha', 3));
      await t.pumpAndSettle();
      expect(find.textContaining('No new chapters yet'), findsOneWidget);

      src.count = 5;
      await t.tap(find.text('Check now').first);
      await t.pumpAndSettle();
      expect(find.text('Today'), findsOneWidget);
      Finder listed(String chapter) => find.descendant(of: find.byType(ListView), matching: find.text(chapter));
      expect(listed('Chapter 5'), findsOneWidget);
      expect(listed('Chapter 4'), findsOneWidget);
      expect(listed('Chapter 3'), findsNothing);
      expect(find.text('2 new chapters'), findsOneWidget);
      // The last check is the list's first line, not a subtitle that makes the title taller.
      final checked = find.textContaining('Checked ');
      expect(checked, findsOneWidget);
      expect(t.getTopLeft(checked).dy, lessThan(t.getTopLeft(find.text('Today')).dy));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('filters reach Updates once turned on there: hidden titles leave the list and the badge, blurred ones show on a tap', (t) async {
    await start(t);
    for (final (id, title) in [('1', 'Alpha'), ('2', 'Beta')]) {
      app.shelf.add(series(id, title, 1));
      app.shelf.refresh(series(id, title, 2));
    }
    app.settings.rules = [BlRule(field: BlField.title, pattern: 'Beta')];
    await t.pumpWidget(const MaterialApp(home: NewChaptersScreen()));
    await t.pumpAndSettle();
    expect(find.text('Beta'), findsOneWidget, reason: 'off by default');
    expect(app.shelf.unseen, 2);

    app.settings.set('bl.updates', true);
    await t.pumpAndSettle();
    expect(find.text('Beta'), findsNothing);
    expect(find.text('Alpha'), findsOneWidget);
    expect(app.shelf.unseen, 1);

    app.settings.rules = [for (final x in const ['Alpha', 'Beta']) BlRule(field: BlField.title, pattern: x)];
    await t.pumpAndSettle();
    expect(find.textContaining('Only titles your filters hide'), findsOneWidget);
    expect(find.textContaining('No new chapters yet'), findsNothing);

    app.settings.rules = [BlRule(field: BlField.title, pattern: 'Beta', action: BlAction.blur)];
    await t.pumpAndSettle();
    expect(find.text('Beta'), findsNothing);
    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(app.shelf.unseen, 2);
    await t.tap(find.text('Blurred by your filters'));
    await t.pumpAndSettle();
    expect(find.text('Beta'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a new chapter downloads from its row', (t) async {
    await start(t);
    final a = series('1', 'Alpha', 1);
    app.shelf.add(a);
    app.shelf.refresh(series('1', 'Alpha', 2));
    app.downloads.setPaused(true);
    await t.pumpWidget(const MaterialApp(home: NewChaptersScreen()));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Download'));
    await t.pump();
    expect(app.downloads.taskFor(a.chapterOf(const Chapter(id: '2', title: ''))), isNotNull);
    expect(find.byTooltip('Cancel download'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the bar shows Updates second with its count, which clears once Updates is open', (t) async {
    await start(t);
    app.shelf.add(series('1', 'Alpha', 1));
    app.shelf.refresh(series('1', 'Alpha', 3));
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    final labels = [for (final d in t.widgetList<NavigationDestination>(find.byType(NavigationDestination))) d.label];
    expect(labels, ['Library', 'Updates', 'Browse', 'History', 'More']);
    expect(find.descendant(of: find.byType(NavigationBar), matching: find.text('2')), findsWidgets);

    await t.tap(find.text('Updates'));
    await t.pumpAndSettle();
    expect(nav.current, 'updates');
    expect(app.shelf.unseen, 0);
    expect(find.descendant(of: find.byType(NavigationBar), matching: find.text('2')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
