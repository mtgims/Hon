import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/models.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'touch_test.dart' show start, ChapterSource;
import 'package:hon/core/work.dart';

class _Gappy extends ChapterSource {
  static final series = Gallery(source: 'gap', id: 'g', title: 'Gappy', kind: 'series', chapters: [
    for (final n in [1.0, 2.0, 5.0, 5.5, 6.0]) Chapter(id: 'en$n', title: 'Chapter $n', number: n, pages: 4, language: 'en'),
    Chapter(id: 'es3', title: 'Capítulo 3', number: 3, pages: 4, language: 'es'),
  ]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => series;
}

void main() {
  test('missing numbers are the whole ones between the first and last', () {
    expect(chapterGaps([1, 2, 5, 5.5, 9]), [(3, 4), (6, 8)]);
    expect(chapterGaps([0, 1, 1.5, 2, null]), isEmpty, reason: 'half chapters and unnumbered ones need nothing');
    expect(chapterGaps([3, 1]), [(2, 2)], reason: 'in any order');
    expect(gapsLabel([(2, 2), (4, 6)]), '2, 4–6');
    expect(gapsLabel([for (var i = 0; i < 8; i++) (i * 3, i * 3)]), '0, 3, 6, 9, 12, 15 and 2 more');
  });

  test('numbers are put in order once each, however a site lists them', () {
    expect(numbersInOrder([1, 2, 2.5, 10]), [1, 2, 2.5, 10]);
    expect(numbersInOrder([10, 2.5, 2, 1]), [1, 2, 2.5, 10]);
    expect(numbersInOrder([3, 1, 3, 2]), [1, 2, 3]);
    expect(numbersInOrder([3, 3, 2]), [2, 3]);
    expect(numbersInOrder([]), isEmpty);
    expect(numbersInOrder([5]), [5]);
  });

  test('one number the site got wrong leaves nothing missing', () {
    final to640 = [for (var n = 1; n <= 640; n++) n.toDouble()];
    expect(chapterGaps([...to640, 6235]), isEmpty);
    expect(chapterGaps([...to640.where((n) => n != 12), 6235]), [(12, 12)], reason: 'one really missing still shows');
    expect(chapterGaps([...to640, 645]), [(641, 644)]);
  });

  testWidgets('a series page says which chapters are missing, in the languages shown, unless turned off', (t) async {
    await start(t, size: const Size(412, 2400)); // the whole list on screen
    app.sources['gap'] = _Gappy();
    Future<void> open() async {
      await t.pumpWidget(MaterialApp(home: DetailScreen(_Gappy.series, key: UniqueKey())));
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    await open();
    expect(find.text('Missing chapter 4'), findsNWidgets(2), reason: 'Spanish has 3; above the list and in it');
    double y(String text) => t.getTopLeft(find.text(text).last).dy;
    expect(y('Missing chapter 4'), allOf(greaterThan(y('Chapter 5.0')), lessThan(y('Capítulo 3'))), reason: 'newest first');
    app.settings.set('detail.chapterOrder', 'oldest');
    await t.pump();
    expect(y('Missing chapter 4'), allOf(greaterThan(y('Capítulo 3')), lessThan(y('Chapter 5.0'))));
    app.settings.set('chapters.languages', 'en');
    await t.pump();
    expect(find.text('Missing chapters 3–4'), findsNWidgets(2));
    expect(y('Missing chapters 3–4'), allOf(greaterThan(y('Chapter 2.0')), lessThan(y('Chapter 5.0'))));
    app.settings.set('chapters.gaps', false);
    await t.pump();
    expect(find.textContaining('Missing chapter'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
