import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/beside.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/history_screen.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/new_chapters_screen.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'new_chapters_test.dart' show SeriesSource, series, start;

/// Reading a chapter asks its source for it; [read] has the ones asked for.
class _Site extends SeriesSource {
  final read = <String>[];
  var asked = 0;
  @override
  Future<Gallery> chapter(Gallery series, String id, {Object? stop}) async {
    read.add(id);
    throw SourceException('Site is down', source: 'site');
  }

  @override
  Future<Gallery> detail(Gallery g, {Object? stop}) async {
    asked++;
    return series(g.id, g.title, count);
  }
}

void main() {
  late _Site site;
  final panel = find.byType(PickedBody);
  Finder inPanel(String s) => find.descendant(of: panel, matching: find.text(s));
  Finder row(String s) => find.descendant(of: find.byType(GalleryCard), matching: find.text(s));

  Future<void> open(WidgetTester t, Widget page, {Size size = const Size(1400, 860)}) async {
    app.sources['site'] = site = _Site();
    addTearDown(() => t.pumpWidget(const SizedBox()));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: page)));
    await t.pumpAndSettle();
  }

  Future<void> twoWithNews(WidgetTester t, {Size size = const Size(1400, 860)}) async {
    await start(t, layout: 'desktop', size: size);
    for (final (id, title) in [('1', 'Alpha'), ('2', 'Beta')]) {
      app.shelf.add(series(id, title, 3));
      app.shelf.refresh(series(id, title, 4));
    }
  }

  Gallery chapter(String id, String title, int n) => series(id, title, 4).chapterOf(series(id, title, 4).chapters[n - 1]);

  /// Its spinner never stops: there are no pages.
  Future<void> settleReader(WidgetTester t) async {
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('Updates shows the chapter picked beside the list, and a double click or Enter reads it', (t) async {
    await twoWithNews(t);
    await open(t, const NewChaptersScreen());
    expect(find.byType(GalleryCard), findsNWidgets(2));
    await t.tap(row('Alpha'));
    await t.pumpAndSettle();
    expect(inPanel('Alpha'), findsOneWidget);
    expect(inPanel('Read: Chapter 4'), findsOneWidget);
    expect(find.byType(DetailScreen), findsNothing);
    expect(site.read, isEmpty);

    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(site.read, ['4']);
  });

  testWidgets('Mark read in the panel dims the row, and Unread only leaves it out until it is off again', (t) async {
    await twoWithNews(t);
    await open(t, const NewChaptersScreen());
    await t.tap(row('Alpha'));
    await t.pumpAndSettle();
    await t.tap(inPanel('Mark read'));
    await t.pumpAndSettle();
    expect(app.history.finished(chapter('1', 'Alpha', 4)), isTrue);
    expect(row('Alpha'), findsOneWidget);

    await t.tap(find.text('Unread only'));
    await t.pumpAndSettle();
    expect(row('Alpha'), findsNothing);
    expect(row('Beta'), findsOneWidget);
    expect(inPanel('Beta'), findsOneWidget, reason: 'the one picked left the list');

    app.history.markRead([chapter('2', 'Beta', 4)]);
    await t.pumpAndSettle();
    expect(find.text('No unread chapters'), findsOneWidget);
    await t.tap(find.text('Unread only'));
    await t.pumpAndSettle();
    expect(find.byType(GalleryCard), findsNWidgets(2));
  });

  testWidgets('a selected row of several chapters marks each once, also with its own rows selected', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    app.shelf.add(series('1', 'Alpha', 1));
    app.shelf.refresh(series('1', 'Alpha', 4));
    await open(t, const NewChaptersScreen());
    expect(inPanel('Read: Chapter 2'), findsOneWidget);
    await t.tap(find.byTooltip('Show each chapter'));
    await t.pumpAndSettle();
    expect(find.byType(GalleryCard), findsNWidgets(4));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tap(row('Chapters 2–4'));
    await t.tap(row('Chapter 3'));
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    app.downloads.setPaused(true);
    await t.tap(find.descendant(of: find.byType(SelectionScope), matching: find.text('Download')));
    await t.pump();
    expect([for (final k in app.downloads.tasks) k.gallery.chapter], ['2', '3', '4']);
  });

  testWidgets('Ctrl+click picks several chapters, two of one series too, to mark together', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    app.settings.set('upd.bySeries', false);
    app.shelf.add(series('1', 'Alpha', 2));
    app.shelf.refresh(series('1', 'Alpha', 4));
    await open(t, const NewChaptersScreen());
    // The page opens on chapter 4: taken along by the first Ctrl+click.
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tap(row('Chapter 3'));
    await t.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byType(SelectionScope), matching: find.text('Mark read')));
    await t.pumpAndSettle();
    expect([for (final n in [1, 2, 3, 4]) if (app.history.finished(chapter('1', 'Alpha', n))) n], [3, 4]);
  });

  Set<String> outlined(WidgetTester t) => {
        for (final e in find.byType(GalleryCard).evaluate())
          if (t.widgetList<Material>(find.descendant(of: find.byWidget(e.widget), matching: find.byType(Material))).first.shape
              case RoundedRectangleBorder(:final side) when side.style == BorderStyle.solid && side.color == Theme.of(e).colorScheme.primary)
            (e.widget as GalleryCard).gallery.title,
      };

  Future<void> threeRead(WidgetTester t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    for (final (id, title) in [('1', 'Alpha'), ('2', 'Beta'), ('3', 'Gamma')]) {
      app.history.record(chapter(id, title, 2), 1);
    }
    await open(t, const HistoryScreen());
  }

  Future<void> tapHolding(WidgetTester t, LogicalKeyboardKey key, String title) async {
    await t.sendKeyDownEvent(key);
    await t.tap(row(title));
    await t.sendKeyUpEvent(key);
    await t.pumpAndSettle();
  }

  testWidgets('Ctrl+click adds to the row clicked before, and every row selected is outlined', (t) async {
    await threeRead(t);
    await t.tap(row('Alpha'));
    await t.pumpAndSettle();
    await tapHolding(t, LogicalKeyboardKey.controlLeft, 'Beta');
    expect(find.text('2 selected'), findsOneWidget);
    expect(outlined(t), {'Alpha', 'Beta'});
    await tapHolding(t, LogicalKeyboardKey.controlLeft, 'Gamma');
    expect(outlined(t), {'Alpha', 'Beta', 'Gamma'});

    await tapHolding(t, LogicalKeyboardKey.controlLeft, 'Alpha');
    expect(find.text('2 selected'), findsOneWidget);
    expect(outlined(t), {'Beta', 'Gamma'}, reason: 'Alpha still has the keyboard, but is not selected');
  });

  testWidgets('selecting moves no row: its bar floats over the list, whose last row still scrolls clear of it', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    for (var i = 0; i < 40; i++) {
      app.history.record(chapter('$i', 'Title $i', 2), 1);
    }
    await open(t, const HistoryScreen());
    final before = t.getRect(row('Title 38'));
    await tapHolding(t, LogicalKeyboardKey.controlLeft, 'Title 38');
    expect(t.getRect(row('Title 38')), before);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyA);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    final bar = t.getRect(find.ancestor(of: find.text('40 selected'), matching: find.byType(Material)).first);
    final list = t.getRect(find.byType(ListView));
    expect(bar.left, greaterThan(list.left));
    expect(bar.right, lessThan(list.right));
    expect(bar.bottom, lessThan(list.bottom));
    final at = t.state<ScrollableState>(find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable))).position;
    for (var i = 0; i < 5; i++) {
      at.jumpTo(at.maxScrollExtent);
      await t.pumpAndSettle();
    }
    expect(t.getRect(find.byType(GalleryCard).last).bottom, lessThanOrEqualTo(bar.top));
  });

  testWidgets('Shift+click selects from the row clicked before', (t) async {
    await threeRead(t);
    await t.tap(row('Gamma'));
    await t.pumpAndSettle();
    await tapHolding(t, LogicalKeyboardKey.shiftLeft, 'Alpha');
    expect(find.text('3 selected'), findsOneWidget);
    expect(outlined(t), {'Alpha', 'Beta', 'Gamma'});
  });

  testWidgets('Ctrl+click adds to the row the page opened on, highlighted without a click', (t) async {
    await threeRead(t);
    final first = t.widget<GalleryCard>(find.byType(GalleryCard).first).gallery.title;
    expect(first, 'Gamma');
    await tapHolding(t, LogicalKeyboardKey.controlLeft, 'Beta');
    expect(find.text('2 selected'), findsOneWidget);
    expect(outlined(t), {'Beta', 'Gamma'});
  });

  testWidgets('History shows where each title stopped, goes on there from the panel, and Remove can be undone', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    app.history.record(chapter('1', 'Alpha', 2), 1);
    app.history.record(chapter('2', 'Beta', 3), 2);
    await open(t, const HistoryScreen());
    expect(row('Chapter 2, page 2 of 4'), findsOneWidget);
    await t.tap(row('Alpha'));
    await t.pumpAndSettle();
    await t.tap(inPanel('Continue: Chapter 2'));
    await settleReader(t);
    expect(t.widget<ReaderScreen>(find.byType(ReaderScreen)).gallery.chapter, '2');
    await t.pumpWidget(const SizedBox());

    await open(t, const HistoryScreen());
    await t.tap(row('Alpha'));
    await t.pumpAndSettle();
    await t.tap(inPanel('Remove'));
    await t.pumpAndSettle();
    expect(row('Alpha'), findsNothing);
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(row('Alpha'), findsOneWidget);
  });

  testWidgets('a title read outside the library asks its site for its chapters only once clicked', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    app.history.record(chapter('1', 'Alpha', 2), 1);
    await open(t, const HistoryScreen());
    await t.pump(const Duration(seconds: 1));
    expect(site.asked, 0);
    await t.tap(row('Alpha'));
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(site.asked, 1);
    expect(inPanel('Chapter 3'), findsOneWidget);
  });

  for (final (name, set) in <(String, void Function())>[
    ('in a narrower window', () {}),
    ('with Settings › Library › Show the picked title beside Updates and History off', () => app.settings.set('days.panel', false)),
  ]) {
    testWidgets('$name there is only the list, and a click opens', (t) async {
      await twoWithNews(t, size: Size(name.startsWith('in') ? 900 : 1400, 860));
      set();
      await open(t, const NewChaptersScreen());
      expect(panel, findsNothing);
      await t.tap(find.text('Alpha'));
      await t.pumpAndSettle();
      expect(site.read, ['4']);
    });
  }

  testWidgets('a double click reads on', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    app.history.record(chapter('1', 'Alpha', 2), 1);
    await open(t, const HistoryScreen());
    await t.tap(row('Alpha'));
    await t.pump(const Duration(milliseconds: 50));
    await t.tap(row('Alpha'));
    await settleReader(t);
    expect(t.widget<ReaderScreen>(find.byType(ReaderScreen)).gallery.chapter, '2');
  });
}
