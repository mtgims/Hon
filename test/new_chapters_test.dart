import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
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
  SeriesSource([this.id = 'site']);
  var count = 3;
  Exception? error;

  /// The chapters asked for, to read them.
  final opened = <String>[];
  @override
  Future<Gallery> chapter(Gallery series, String id, {Object? stop}) async {
    opened.add(id);
    throw SourceException('Site is down', source: 'site');
  }

  @override
  final String id;
  @override
  String get name => 'Site';
  @override
  bool get signedIn => false;
  @override
  bool get hasFavorites => false;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    if (error case final e?) throw e;
    return id == 'site' ? series(g.id, g.title, count) : Gallery(source: id, id: g.id, title: g.title, kind: 'series');
  }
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
    ..set('theme.motion', 'off');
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
      expect(listed('Chapters 4–5'), findsOneWidget);
      expect(listed('Chapter 5'), findsNothing);
      await t.tap(find.byTooltip('Show each chapter'));
      await t.pumpAndSettle();
      expect(listed('Chapter 5'), findsOneWidget);
      expect(listed('Chapter 4'), findsOneWidget);
      expect(listed('Chapter 3'), findsNothing);
      await t.tap(find.byTooltip('Hide each chapter'));
      await t.pumpAndSettle();
      expect(listed('Chapter 5'), findsNothing);
      app.settings.set('upd.bySeries', false);
      await t.pumpAndSettle();
      expect(listed('Chapter 5'), findsOneWidget);
      expect(listed('Chapter 4'), findsOneWidget);
      expect(listed('Chapters 4–5'), findsNothing);
      expect(find.text('2 new chapters'), findsOneWidget);
      // The last check is the list's first line, not a subtitle that makes the title taller.
      final checked = find.textContaining('Checked ');
      expect(checked, findsOneWidget);
      expect(t.getTopLeft(checked).dy, lessThan(t.getTopLeft(find.text('Today')).dy));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final (layout, size) in const [('desktop', Size(1400, 860)), ('touch', Size(390, 844))]) {
    testWidgets('titles that failed are a tap away in Updates, and Try again takes those that answer off ($layout)', (t) async {
      final src = await start(t, layout: layout, size: size), other = SeriesSource('other');
      app.sources['other'] = other;
      other.error = SourceException('Connection refused');
      app.shelf
        ..add(series('1', 'Alpha', 3))
        ..add(Gallery(source: 'other', id: '1', title: 'Beta', kind: 'series'))
        ..add(Gallery(source: 'other', id: '2', title: 'Gamma', kind: 'series'));
      await t.pumpWidget(const MaterialApp(home: NewChaptersScreen()));
      await t.pumpAndSettle();
      expect(find.textContaining("couldn't be checked"), findsNothing);
      src.count = 4;
      await t.tap(find.text('Check now').first);
      await t.pumpAndSettle();
      expect(find.text('Chapter 4').hitTestable(), findsWidgets);
      await t.tap(find.text("2 titles couldn't be checked"));
      await t.pumpAndSettle();
      expect(find.text('Beta'), findsOneWidget);
      expect(find.text('Gamma'), findsOneWidget);
      expect(find.text('Alpha'), findsNothing);
      expect(find.textContaining('Not answering · since '), findsNWidgets(2));

      other.error = null;
      await t.tap(find.text('Try again').last);
      await t.pumpAndSettle();
      expect(find.text('Every title was checked'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('titles that failed are told before the library was ever checked as a whole', (t) async {
    final src = await start(t);
    app.sources['other'] = SeriesSource('other')..error = SourceException('Connection refused');
    app.shelf
      ..add(series('1', 'Alpha', 3))
      ..add(Gallery(source: 'other', id: '1', title: 'Beta', kind: 'series'));
    src.count = 4;
    await app.checkUpdates(keys: {'site:1', 'other:1'});
    await t.pumpWidget(const MaterialApp(home: NewChaptersScreen()));
    await t.pumpAndSettle();
    expect(find.text('Chapter 4'), findsOneWidget);
    expect(find.text("1 title couldn't be checked"), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a chapter read in another copy is read in Updates, opens there and is marked with it', (t) async {
    final src = await start(t);
    Chapter c(String id, int n, {String l = 'en'}) => Chapter(id: id, title: '', number: n.toDouble(), language: l, pages: 4);
    final had = [c('a1', 1), c('a2', 2), c('a3', 3)];
    final all = series('1', 'Alpha', 1)..chapters = [...had, c('b2', 2), c('b3', 3), c('s3', 3, l: 'es')];
    app.settings.set('upd.bySeries', false);
    app.settings.set('chapters.languages', 'en');
    app.shelf.add(series('1', 'Alpha', 1)..chapters = [had.first]);
    await app.shelf.refresh(series('1', 'Alpha', 1)..chapters = had);
    await app.shelf.refresh(all);
    expect([for (final u in app.shelf.shownUpdates) u.chapter.id], ['a3', 'a2']);
    await t.pumpWidget(const MaterialApp(home: NewChaptersScreen()));
    await t.pumpAndSettle();
    double shade(int n) => t.widget<Opacity>(find.ancestor(of: find.text('Chapter $n'), matching: find.byType(Opacity)).first).opacity;

    app.history
      ..markRead([all.chapterOf(all.chapters[3])])
      ..markRead([all.chapterOf(all.chapters[5])]);
    await t.pumpAndSettle();
    expect((shade(2), shade(3)), (.5, 1), reason: 'the Spanish copy is not the one they read');

    app.settings.set('upd.unread', true);
    await t.pumpAndSettle();
    expect(find.text('Chapter 2'), findsNothing);
    app.settings.set('upd.unread', false);
    await t.pumpAndSettle();

    app.history.markRead([all.chapterOf(all.chapters[1])]);
    await t.pumpAndSettle();
    await t.longPress(find.text('Chapter 2'));
    await t.pumpAndSettle();
    await t.tap(find.text('Mark unread'));
    await t.pumpAndSettle();
    expect(shade(2), 1);
    expect([for (final i in [1, 3]) app.history.of(all.chapterOf(all.chapters[i]))], [null, null]);

    app.history.record(all.chapterOf(all.chapters[4]), 1);
    await t.pumpAndSettle();
    await t.tap(find.text('Chapter 3'));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(src.opened, ['b3'], reason: 'the copy begun');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 7));
  });

  testWidgets('a language or group hidden later leaves Updates and its count at once', (t) async {
    await start(t);
    Chapter c(int n, String l, [String g = '']) => Chapter(id: '$l$n$g', title: '', number: n.toDouble(), language: l, groups: [if (g.isNotEmpty) g], pages: 4);
    Gallery alpha(List<Chapter> l) => series('1', 'Alpha', 1)..chapters = l;
    app.shelf.add(alpha([c(1, 'en')]));
    await app.shelf.refresh(alpha([c(1, 'en'), c(2, 'en'), c(3, 'es'), c(4, 'en', 'Late Scans')]));
    app.settings.set('upd.bySeries', false);
    await t.pumpWidget(const MaterialApp(home: NewChaptersScreen()));
    await t.pumpAndSettle();
    expect(find.textContaining('Chapter 3'), findsOneWidget);
    expect(app.shelf.unseen, 3);

    app.settings.setChapterFilter('site:1', const ChapterFilter(languages: {'en'}, hiddenGroups: {'Late Scans'}));
    await t.pumpAndSettle();
    expect(find.textContaining('Chapter 2'), findsOneWidget);
    expect(find.textContaining('Chapter 3'), findsNothing);
    expect(find.textContaining('Chapter 4'), findsNothing);
    expect(app.shelf.unseen, 1);
    await t.pumpWidget(const SizedBox());
  });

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

  testWidgets('a row of several chapters downloads and marks them all, and reads the first unread', (t) async {
    final src = await start(t);
    final a = series('1', 'Alpha', 5);
    Gallery chapter(int n) => a.chapterOf(a.chapters[n - 1]);
    app.shelf.add(series('1', 'Alpha', 1));
    app.shelf.refresh(a);
    app.downloads.setPaused(true);
    app.history.markRead([chapter(2)]);
    src.count = 5;
    await t.pumpWidget(const MaterialApp(home: NewChaptersScreen()));
    await t.pumpAndSettle();
    expect(find.text('Chapters 2–5'), findsOneWidget);
    double shade() => t.widget<Opacity>(find.ancestor(of: find.text('Chapters 2–5'), matching: find.byType(Opacity)).first).opacity;
    expect(shade(), 1, reason: 'half read');

    await t.tap(find.byTooltip('Download'));
    await t.pump();
    expect([for (final k in app.downloads.tasks) k.gallery.chapter], ['2', '3', '4', '5']);
    await t.tap(find.byTooltip('Cancel download'));
    await t.pumpAndSettle();
    expect(app.downloads.tasks, isEmpty);

    await t.tap(find.text('Alpha'));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(src.opened, ['3'], reason: '2 was read');
    Navigator.of(t.element(find.byType(NewChaptersScreen, skipOffstage: false))).popUntil((r) => r.isFirst);
    await t.pumpAndSettle();

    await t.longPress(find.text('Chapters 2–5'));
    await t.pumpAndSettle();
    await t.tap(find.text('Mark read'));
    await t.pumpAndSettle();
    expect([for (var n = 1; n <= 5; n++) if (app.history.finished(chapter(n))) n], [2, 3, 4, 5]);
    expect(shade(), .5);

    app.history.markUnread([chapter(4), chapter(5)]);
    app.settings.set('upd.unread', true);
    await t.pumpAndSettle();
    expect(find.text('Chapters 4–5'), findsOneWidget, reason: 'the read ones are left out');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 7));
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
