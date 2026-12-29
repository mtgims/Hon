import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/chapter_filter_sheet.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/title_page.dart';
import 'package:material_ui/material_ui.dart';

import 'touch_test.dart' show start, ChapterSource;
import 'package:hon/core/work.dart';
import 'package:hon/ui/kit/kit.dart' show FieldRow;
import 'package:hon/ui/navigation.dart';

class _Mixed extends ChapterSource {
  static final series = Gallery(source: 'ch', id: 'm', title: 'Mixed', kind: 'series', chapters: [
    for (var i = 1; i <= 3; i++) ...[
      Chapter(id: 'en$i', title: 'Chapter $i', number: i.toDouble(), pages: 4, language: 'en', groups: ['Alpha Scans']),
      Chapter(id: 'es$i', title: 'Capítulo $i', number: i.toDouble(), pages: 4, language: 'es', groups: ['Beta']),
    ],
  ]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => series;
}

void main() {
  test('a chapter is the same under a new id when its number, language and groups say so, and only when just one could be', () {
    Chapter c(String id, double? n, {String lang = 'en', List<String> by = const [], String title = ''}) =>
        Chapter(id: id, title: title, number: n, language: lang, groups: by);
    Map<String, String> found(List<Chapter> old, List<Chapter> now) => relisted(old, now).map((k, v) => MapEntry(k, v.id));

    expect(found([c('a', 1), c('b', 2)], [c('x', 1), c('b', 2), c('y', 3)]), {'a': 'x'});
    expect(found([c('a', 1)], [c('a', 1), c('x', 1)]), isEmpty, reason: 'another upload beside it');
    expect(found([c('a', 1, lang: 'en')], [c('x', 1, lang: 'es')]), isEmpty);
    expect(found([c('a', 1, by: ['A']), c('b', 1, by: ['B'])], [c('y', 1, by: ['B']), c('x', 1, by: ['A'])]), {'a': 'x', 'b': 'y'});
    expect(found([c('a', 1, by: ['A'])], [c('x', 1, by: ['A, Inc'])]), {'a': 'x'}, reason: 'the group renamed');
    expect(found([c('a', 1, by: ['A'])], [c('x', 1, by: ['B']), c('y', 1, by: ['C'])]), isEmpty, reason: 'either could be it');
    expect(found([c('a', null, title: 'Extra'), c('b', null)], [c('x', null, title: 'Extra'), c('y', null)]), {'a': 'x'});
  });

  test('one copy of each chapter finds a repeat wherever it is in the list', () {
    List<double?> shown(List<double?> numbers) => [
          for (final c in pickChapters([for (final (i, n) in numbers.indexed) Chapter(id: '$i', title: '', number: n)],
              const ChapterFilter(onePerNumber: true), (c) => c, isRead: (_) => false, isSaved: (_) => false))
            c.number
        ];
    expect(shown([3, 2, null, 1]), [3, 2, null, 1]);
    expect(shown([1, 2, 3, 2]), [1, 3, 2]);
    expect(shown([5, 4, 4, 3]), [5, 4, 3]);
    expect(shown([2, 1, 3, 1]), [2, 3, 1]);
  });

  testWidgets('a series shows one copy of each chapter by default, and all of them once turned off', (t) async {
    await start(t);
    List<Chapter> shown() => pickChapters(_Mixed.series.chapters, app.settings.chapterFilterFor(_Mixed.series.key), (c) => c,
        isRead: (_) => false, isSaved: (_) => false);
    expect(shown().map((c) => c.number), [1, 2, 3]);
    app.settings.set('chapters.onePerNumber', false);
    expect(shown(), hasLength(6));
  });

  for (final (name, size, layout, style) in [
    ('phone', const Size(412, 915), 'touch', 'material'),
    ('phone, iOS style', const Size(390, 844), 'touch', 'ios'),
    ('tablet', const Size(1024, 1366), 'touch', 'material'),
    ('desktop 640', const Size(640, 800), 'desktop', 'material'),
    ('desktop 1400', const Size(1400, 900), 'desktop', 'material'),
  ]) {
    testWidgets("a series' chapters filter by language from its page ($name)", (t) async {
      await start(t, size: size);
      app.settings
        ..set('ui.layout', layout)
        ..set('ui.style', style)
        ..set('chapters.onePerNumber', false);
      app.sources['ch'] = _Mixed();
      await t.pumpWidget(const ReaderApp());
      await t.pump();
      app.settings.nav = [...app.settings.nav, 'search']; // not in the default bar
      await t.pump();
      nav.go('search');
      await t.pumpAndSettle();
      nav.keys['search']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(_Mixed.series)));
      await t.pumpAndSettle();
      Future<void> show(Finder f) => t.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).at(find.byType(Scrollable).evaluate().length > 1 ? 1 : 0));

      await show(find.text('Chapters (6)'));
      await t.tap(find.byTooltip('Filter chapters'));
      await t.pumpAndSettle();
      expect(find.byType(ChapterFilterPanel), findsOneWidget);
      expect(find.text('Showing all 6'), findsOneWidget);
      Future<void> inPanel(Finder f) async {
        await t.scrollUntilVisible(f, 100,
            scrollable: find.descendant(of: find.byType(ChapterFilterPanel), matching: find.byType(Scrollable)).first);
        await t.ensureVisible(f);
        await t.pumpAndSettle();
      }
      await inPanel(find.text('Spanish'));
      final spanish = find.ancestor(of: find.text('Spanish'), matching: find.byType(FieldRow)).first;
      await t.tap(find.descendant(of: spanish, matching: find.byType(Switch)));
      await t.pumpAndSettle();
      expect(find.text('Showing 3 of 6'), findsOneWidget);
      expect(t.takeException(), isNull);
      // Tapping a language's name shows only it; again, every language.
      await inPanel(find.text('Spanish'));
      await t.tap(find.text('Spanish'));
      await t.pumpAndSettle();
      expect(app.settings.chapterFilterFor(_Mixed.series.key).languages, {'es'});
      await t.tap(find.text('Spanish'));
      await t.pumpAndSettle();
      expect(find.text('Showing all 6'), findsOneWidget);
      await inPanel(find.text('English'));
      await t.tap(find.text('English'));
      await t.pumpAndSettle();
      expect(find.text('Showing 3 of 6'), findsOneWidget);

      Navigator.of(t.element(find.byType(ChapterFilterPanel))).pop();
      await t.pumpAndSettle();
      expect(find.text('Chapters (3 of 6)'), findsOneWidget);
      expect(find.byTooltip('Filter chapters (on)'), findsOneWidget);
      expect(find.text('Capítulo 1'), findsNothing);
      // On wide screens the download button is in the header, above the chapters.
      final page = find.descendant(of: find.byType(TitlePage), matching: find.byType(Scrollable), skipOffstage: false).first;
      t.state<ScrollableState>(page).position.jumpTo(0);
      await t.pumpAndSettle();
      final label = find.byWidgetPredicate((w) =>
          (w is Text && (w.data ?? '').contains('Download 3 chapters')) || (w is Tooltip && w.message == 'Download 3 chapters'));
      expect(label, findsWidgets, reason: 'only what is shown');

      // Hiding the last group too leaves nothing, and says how to get them back.
      app.settings.setChapterFilter(_Mixed.series.key, app.settings.chapterFilterFor(_Mixed.series.key).copyWith(hiddenGroups: {'Alpha Scans'}));
      await t.pumpAndSettle();
      await show(find.text('No chapters match the filter'));
      await t.tap(find.text('Show all'));
      await t.pumpAndSettle();
      await show(find.text('Chapters (6)'));
      expect(app.settings.hasChapterFilter(_Mixed.series.key), isFalse);
    });
  }
}
