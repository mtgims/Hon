import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;
import 'short_pages_test.dart' show mainList;
import 'touch_test.dart' show ChapterSource;
import 'package:hon/core/work.dart';
import 'package:hon/ui/navigation.dart';

class _Series extends ChapterSource {
  static final series = Gallery(source: 'ch', id: 'long', title: 'Long', kind: 'series', chapters: [
    for (var i = 1; i <= 270; i++) Chapter(id: 'c$i', title: 'Episode $i', number: i.toDouble(), pages: 4),
  ]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => series;
}

class _Tagged extends ChapterSource {
  _Tagged(this.g);
  final Gallery g;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => this.g;
}

final _rows = find.byWidgetPredicate((w) => w is RowIconButton);

void main() {
  testWidgets('a series page builds its chapters a frame after it opens, and is long from the start', (t) async {
    await start(t, layout: 'touch', size: const Size(400, 900));
    app.sources['ch'] = _Series();
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.keys['library']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(_Series.series)));
    await t.pump();
    expect(find.byType(DetailScreen), findsOneWidget);
    expect(_rows, findsNothing);
    // Longer than the screen already, so the shell doesn't take it for a short page.
    expect(mainList(t)!.maxScrollExtent, greaterThan(0));
    await t.pump(const Duration(milliseconds: 8));
    expect(_rows, findsWidgets);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets("a series page shows its tags above the chapters, and its description cut at the limit", (t) async {
    await start(t, layout: 'touch', size: const Size(400, 900));
    final about = List.filled(100, 'word').join(' ');
    final g = Gallery(source: 'ch', id: 'tagged', title: 'Tagged', kind: 'series', description: about, tags: [Tag.parse('tag:sword')], chapters: [
      for (var i = 1; i <= 30; i++) Chapter(id: 'c$i', title: 'Episode $i', number: i.toDouble(), pages: 4),
    ]);
    app.sources['ch'] = _Tagged(g);
    await t.pumpWidget(MaterialApp(home: DetailScreen(g)));
    await t.pumpAndSettle();
    final firstRow = find.byWidgetPredicate((w) => w is RowIconButton, skipOffstage: false).first;
    expect(t.getRect(find.text('sword')).bottom, lessThan(t.getRect(firstRow).top));
    expect(find.byType(FoldChips), findsOneWidget, reason: "the catalogue's tags");
    expect(find.text('About'), findsNothing);
    final chip = find.descendant(of: find.byType(TagChip), matching: find.byType(Ink));
    final desc = find.byWidgetPredicate((w) => w is SelectableText && (w.data ?? '').startsWith('word'));
    expect(t.getRect(chip).left, t.getRect(desc).left, reason: 'chips line up with the text');
    expect(t.getRect(desc).top, greaterThan(t.getRect(chip).bottom), reason: 'tags, then the description');
    final text = find.byWidgetPredicate((w) => w is SelectableText && (w.data ?? '').startsWith('word'));
    // 300 characters end inside the 61st word; the cut is at the space before it.
    expect(t.widget<SelectableText>(text).data, '${List.filled(60, 'word').join(' ')}…');
    await t.tap(find.descendant(of: find.byType(FoldText), matching: find.text('More')));
    await t.pump();
    expect(t.widget<SelectableText>(text).data, about);
  });

  test('a gallery builds its key once', () {
    final g = _Series.series.chapterOf(_Series.series.chapters.first);
    expect(identical(g.key, g.key), isTrue);
    expect(g.key, 'ch:long#c1');
    expect(identical(g.seriesKey, g.seriesKey), isTrue);
  });
}
