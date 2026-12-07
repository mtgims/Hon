import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/desktop.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/shell.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;
import 'short_pages_test.dart' show mainList;
import 'touch_test.dart' show ChapterSource;

class _Series extends ChapterSource {
  static final series = Gallery(source: 'ch', id: 'long', title: 'Long', kind: 'series', chapters: [
    for (var i = 1; i <= 270; i++) Chapter(id: 'c$i', title: 'Episode $i', number: i.toDouble(), pages: 4),
  ]);
  @override
  Future<Gallery> detail(Gallery g) async => series;
}

final _rows = find.byWidgetPredicate((w) => w is RowIconButton);

void main() {
  // On the owner's phone the frame that opened a 270-chapter series took 10–13 ms (budget 8.3
  // at 120 Hz): the header, both bars and the first chapter rows all in one.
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

  test('a gallery builds its key once', () {
    final g = _Series.series.chapterOf(_Series.series.chapters.first);
    expect(identical(g.key, g.key), isTrue);
    expect(g.key, 'ch:long#c1');
    expect(identical(g.seriesKey, g.seriesKey), isTrue);
  });
}
