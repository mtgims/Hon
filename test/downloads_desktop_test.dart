import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/beside.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/downloads_screen.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/picked_series.dart';
import 'package:material_ui/material_ui.dart';

import 'library_screen_test.dart' show fill, series, start;

void main() {
  Finder row(String s) => find.ancestor(of: find.text(s), matching: find.byType(GalleryCard));
  Finder inRow(String title, Finder what) => find.descendant(of: row(title), matching: what);
  DlTask task(String title) => app.downloads.tasks.singleWhere((t) => t.gallery.title == title);

  /// Paused as a whole, so nothing asks a site for anything.
  Future<void> open(WidgetTester t, {Size size = const Size(1400, 860), String view = 'queue'}) async {
    await start(t, layout: 'desktop', size: size);
    app.downloads.paused = true;
    final s = series('s', 'Series');
    app.downloads.tasks.addAll([
      DlTask(s.chapterOf(s.chapters.first), DlStatus.running)..done = 1,
      DlTask(Gallery(source: 'plain', id: 'w', title: 'Waits', pages: 10)),
      DlTask(Gallery(source: 'plain', id: 'p', title: 'Stopped', pages: 10), DlStatus.paused)..done = 5,
      DlTask(Gallery(source: 'plain', id: 'f', title: 'Broken', pages: 10), DlStatus.failed)..error = 'The site is down',
      DlTask(Gallery(source: 'plain', id: 'd', title: 'Ready', pages: 10), DlStatus.done),
    ]);
    nav.downloadsView.value = view;
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      app.downloads.tasks.clear();
    });
    await t.pumpWidget(const MaterialApp(home: DownloadsScreen()));
    // The running one's bar never settles in a series asked for its chapters.
    await t.pump(const Duration(milliseconds: 300));
  }

  Future<void> hold(WidgetTester t, List<String> titles) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    for (final s in titles) {
      await t.tap(row(s));
      await t.pump();
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
  }

  testWidgets('a row says which chapter, how far it is and why it failed', (t) async {
    await open(t);
    expect(inRow('Series', find.text('Chapter 1')), findsOneWidget);
    expect(inRow('Series', find.text('1 of 4 pages')), findsOneWidget);
    expect(inRow('Waits', find.text('Waiting')), findsOneWidget);
    expect(t.widget<ProgressBar>(inRow('Stopped', find.byType(ProgressBar))).value, .5);
    expect(inRow('Broken', find.text('The site is down')), findsOneWidget);
    expect(inRow('Ready', find.text('10 pages saved')), findsOneWidget);
    expect(inRow('Ready', find.byType(ProgressBar)), findsNothing);
  });

  testWidgets('sites that need the user leave the list its room however many, and stay when the filter lists nothing', (t) async {
    await open(t, size: const Size(940, 640));
    for (var i = 0; i < 12; i++) {
      app.downloads
        ..tasks.add(DlTask(Gallery(source: 'site$i', id: '1', title: 'Behind $i', pages: 3)))
        ..needs('site$i', 'login');
    }
    await t.pump();
    expect(t.takeException(), isNull);
    expect(row('Series').hitTestable(), findsOneWidget);
    expect(find.text('site0 needs a sign-in').hitTestable(), findsOneWidget);
    app.downloads.tasks.removeWhere((x) => x.status == DlStatus.failed);
    await t.tap(find.text('All'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('Failed').last);
    await t.pumpAndSettle();
    expect(find.text('No downloads here'), findsOneWidget);
    expect(find.text('site0 needs a sign-in'), findsOneWidget);
  });

  testWidgets('its buttons pause, resume, try again and remove', (t) async {
    await open(t);
    await t.tap(inRow('Waits', find.byTooltip('Pause')));
    await t.tap(inRow('Stopped', find.byTooltip('Resume')));
    await t.tap(inRow('Broken', find.byTooltip('Retry')));
    await t.tap(inRow('Ready', find.byTooltip('Remove from list')));
    await t.pumpAndSettle();
    expect(task('Waits').status, DlStatus.paused);
    expect(task('Stopped').status, DlStatus.queued);
    expect(task('Broken').status, DlStatus.queued);
    expect(row('Ready'), findsNothing);
  });

  testWidgets('a waiting one goes first or last from its menu, several from the bar', (t) async {
    await open(t);
    app.downloads.tasks.add(DlTask(Gallery(source: 'plain', id: 'l', title: 'Later', pages: 10)));
    app.downloads.add(Gallery(source: 'plain', id: 'z', title: 'Latest', pages: 10));
    await t.pumpAndSettle();
    List<String> waiting() => [for (final t in app.downloads.tasks) if (t.status == DlStatus.queued) t.gallery.title];
    Future<void> menu(String title, String? pick) async {
      await t.tap(row(title), buttons: kSecondaryButton);
      await t.pumpAndSettle();
      if (pick == null) {
        expect(find.text('Download first'), findsNothing);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await t.tap(find.text(pick));
      }
      await t.pumpAndSettle();
    }

    expect(waiting(), ['Waits', 'Later', 'Latest']);
    await menu('Latest', 'Download first');
    expect(waiting(), ['Latest', 'Waits', 'Later']);
    await menu('Latest', 'Download last');
    expect(waiting(), ['Waits', 'Later', 'Latest']);
    await menu('Broken', null);

    await hold(t, ['Later', 'Latest', 'Broken']);
    await t.tap(find.text('Download first'));
    await t.pumpAndSettle();
    expect(waiting(), ['Later', 'Latest', 'Waits']);
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('one waiting for Wi-Fi says so, and its menu starts it now', (t) async {
    await open(t);
    app.downloads.metered = true;
    app.downloads.add(Gallery(source: 'plain', id: 'n', title: 'New chapter', pages: 10), auto: true);
    await t.pumpAndSettle();
    expect(inRow('New chapter', find.text('Waiting for Wi-Fi')), findsOneWidget);
    expect(inRow('Waits', find.text('Waiting')), findsOneWidget);
    await t.tap(row('New chapter'), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Download now'));
    await t.pumpAndSettle();
    expect(inRow('New chapter', find.text('Waiting')), findsOneWidget);
    expect(task('New chapter').auto, isFalse);
  });

  testWidgets('a click picks a row, and a double click opens its page', (t) async {
    await open(t);
    await t.tap(row('Waits'));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byType(DetailScreen), findsNothing);
    await t.tap(row('Waits'));
    await t.pump(const Duration(milliseconds: 60));
    await t.tap(row('Waits'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byType(DetailScreen), findsOneWidget);
  });

  testWidgets('several selected are paused, resumed and removed together, the unfinished after asking', (t) async {
    await open(t);
    await hold(t, ['Series', 'Waits']);
    expect(find.text('Resume'), findsNothing, reason: 'neither is stopped');
    await t.tap(find.text('Pause'));
    await t.pumpAndSettle();
    expect([task('Series').status, task('Waits').status], [DlStatus.paused, DlStatus.paused]);
    expect(find.textContaining('selected'), findsNothing);

    await hold(t, ['Waits', 'Broken']);
    await t.tap(find.text('Resume'));
    await t.pumpAndSettle();
    expect([task('Waits').status, task('Broken').status], [DlStatus.queued, DlStatus.queued]);

    await hold(t, ['Waits', 'Broken', 'Ready']);
    await t.tap(find.text('Remove from list'));
    await t.pumpAndSettle();
    expect(find.text('Cancel 2 downloads?'), findsOneWidget);
    await t.tap(find.text('Keep them'));
    await t.pumpAndSettle();
    expect(app.downloads.tasks, hasLength(5));
    await t.tap(find.text('Remove from list'));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel all'));
    await t.pumpAndSettle();
    expect([for (final d in app.downloads.tasks) d.gallery.title], ['Series', 'Stopped']);
  });

  testWidgets('a selected download that leaves the list is no longer selected', (t) async {
    await open(t);
    await hold(t, ['Waits', 'Stopped']);
    expect(find.text('2 selected'), findsOneWidget);
    app.downloads.remove(task('Waits'));
    await t.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
  });

  testWidgets('the list can show only what failed', (t) async {
    await open(t);
    await t.tap(find.byTooltip('Show: All'));
    await t.pumpAndSettle();
    await t.tap(find.text('Failed').last);
    await t.pumpAndSettle();
    expect(find.byType(GalleryCard), findsOneWidget);
    expect(row('Broken'), findsOneWidget);
  });

  for (final width in const [1900.0, 1400.0, 1100.0, 640.0]) {
    testWidgets('the switch stays where it is between the queue and Saved (${width.toInt()} px)', (t) async {
      await open(t, size: Size(width, 860));
      fill();
      await t.pumpWidget(const ReaderApp());
      nav.go('downloads');
      await t.pump(const Duration(milliseconds: 300));
      final before = t.getRect(find.textContaining('Queue'));
      await t.tap(find.textContaining('Saved'));
      await t.pumpAndSettle();
      expect(find.byType(PickedSeries), width > 1100 ? findsOneWidget : findsNothing, reason: 'beside the sidebar, 1100 px has no room for it');
      expect(t.getRect(find.textContaining('Queue')), before);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('Saved shows the title picked beside the covers, and Hon can be told not to', (t) async {
    await open(t, view: 'saved');
    fill();
    await t.pumpAndSettle();
    await t.tap(row('Delta'));
    await t.pumpAndSettle();
    expect(find.byType(DetailScreen), findsNothing);
    expect(find.descendant(of: find.byType(PickedSeries), matching: find.text('Delta')), findsOneWidget);
    app.settings.set('lib.panel', false);
    await t.pumpAndSettle();
    expect(find.byType(PickedSeries), findsNothing);
    expect(find.byType(Beside), findsOneWidget);
  });
}
