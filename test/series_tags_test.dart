import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/l10n.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/title_page.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;
import 'touch_test.dart' show ChapterSource;

// BaeToon's Pick Me Up: the site gives four people as one name, as both its author and artist.
const _people = 'hermod (헤르모드), u-ne cho (조우네), redice studio (레드아이스 스튜디오), wasakbasak (redice studio)';

class _Series extends ChapterSource {
  static final series = Gallery(source: 'ch', id: 's', title: 'Pick Me Up', kind: 'series', tags: [
    Tag('author', _people),
    Tag('artist', _people),
    for (final g in ['action', 'adventure', 'fantasy', 'drama', 'isekai', 'system', 'game', 'dungeons', 'regression', 'gacha']) Tag('tag', g),
  ], chapters: [
    for (var i = 1; i <= 30; i++) Chapter(id: 'c$i', title: 'Chapter $i', number: i.toDouble(), pages: 4),
  ]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => series;
}

class _Genres extends ChapterSource {
  static final series = Gallery(source: 'ch', id: 's', title: 'Moon', kind: 'series', tags: [Tag('genre', 'fantasy')], chapters: [Chapter(id: 'c1', title: 'One', number: 1, pages: 4)]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => series;
}

void main() {
  testWidgets('kinds of tag have their name in the user\'s language', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    setLanguage('es-419');
    addTearDown(() => setLanguage('en'));
    app.sources['ch'] = _Genres();
    await t.pumpWidget(MaterialApp(home: DetailScreen(_Genres.series)));
    await t.pumpAndSettle();
    expect(find.text('Género', skipOffstage: false), findsOneWidget);
    expect(find.text('genre', skipOffstage: false), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  for (final (name, size, layout) in [('phone', const Size(390, 844), 'touch'), ('desktop', const Size(1400, 900), 'desktop')]) {
    testWidgets("a series' tags come before its chapters or beside them, cut to the tag rows, and a name longer than the row stays on screen ($name)", (t) async {
      await start(t, layout: layout, size: size, style: 'material');
      app.settings.set('detail.tagRows', 2.0);
      app.sources['ch'] = _Series();
      app.shelf.add(_Series.series);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      nav.keys[nav.current]!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(_Series.series)));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: 'nothing overflows');

      final chip = find.ancestor(of: find.text(_people), matching: find.byType(SmallChip));
      expect(chip, findsOneWidget, reason: 'the artist; the author is the same name');
      final page = t.getRect(find.byType(DetailScreen));
      expect(t.getRect(chip).right, lessThanOrEqualTo(page.right), reason: 'the long name wraps inside its chip');
      final chapters = t.getRect(find.descendant(of: find.byType(TitlePage), matching: layout == 'desktop' ? find.text('Chapters (30)') : find.text('Chapters')).last);
      if (layout == 'desktop') {
        expect(t.getRect(chip).right, lessThan(chapters.left), reason: 'beside the chapters');
      } else {
        expect(t.getRect(chip).bottom, lessThan(chapters.top), reason: 'before the chapters');
      }
      expect(find.text('gacha'), findsNothing, reason: 'past the tag rows until opened');
      expect(find.byTooltip('More'), findsWidgets);

      // The people line keeps each name's words together.
      expect(find.text(_people.replaceAll(' ', '\u00a0')), findsOneWidget, reason: 'once in the people line, though both author and artist');
      await t.pumpWidget(const SizedBox());
    });
  }
}
