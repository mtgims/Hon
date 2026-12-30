import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:material_ui/material_ui.dart';

Gallery series(String id, {String category = '', List<Tag> tags = const []}) =>
    Gallery(source: 'none', id: id, title: 'Series $id', kind: 'series', category: category, tags: [...tags],
        chapters: [for (var i = 1; i <= 2; i++) Chapter(id: 'c$i', title: '', number: i.toDouble(), pages: 4)]);

Future<void> start(WidgetTester t) async {
  t.view.physicalSize = const Size(375, 834);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', 'touch')
    ..set('theme.motion', 'off');
}

/// A chapter opened the way Hon opens one: the series' chapter, with its kind and tags.
Future<void> read(WidgetTester t, Gallery g) async {
  await t.pumpWidget(MaterialApp(home: ReaderScreen(g, pages: [for (var i = 0; i < 4; i++) FilePage(File('/nonexistent/$i.png'))])));
  await t.pump(const Duration(milliseconds: 300));
}

bool continuous(WidgetTester t) => find.byType(ListView).evaluate().isNotEmpty && find.byType(PageView).evaluate().isEmpty;

void main() {
  testWidgets('manhwa, manhua, webtoons and long strips open in continuous scroll; manga in pages', (t) async {
    await start(t);
    for (final g in [
      series('a', category: 'Manhwa'),
      series('b', category: 'Manhua'),
      series('c', tags: [Tag('type', 'webtoon')]),
      series('d', category: 'Comic', tags: [Tag('format', 'long strip')]),
      series('e', category: 'Manhwa 18+'),
    ]) {
      await read(t, g.chapterOf(g.chapters.first));
      expect(continuous(t), isTrue, reason: '${g.category} ${g.tags}');
    }
    for (final g in [series('f', category: 'Manga'), series('g'), series('h', tags: [Tag('type', 'manga')])]) {
      await read(t, g.chapterOf(g.chapters.first));
      expect(continuous(t), isFalse, reason: '${g.category} ${g.tags}');
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('both defaults and the words are the user’s', (t) async {
    await start(t);
    final manhwa = series('a', category: 'Manhwa'), manga = series('b', category: 'Manga');
    app.settings
      ..set('reader.modeStrip', 'vertical')
      ..set('reader.modeManga', 'ltr')
      ..set('reader.mode', 'rtl');
    expect(app.settings.modeFor(manhwa), 'vertical');
    expect(app.settings.modeFor(manga), 'ltr');
    app.settings.set('reader.stripKinds', 'manga');
    expect(app.settings.modeFor(manga), 'vertical');
    expect(app.settings.modeFor(manhwa), 'rtl');
    app.settings.set('reader.stripKinds', '');
    expect(app.settings.readsAsStrip(manhwa), isFalse);
  });

  testWidgets('the reader’s menu picks a mode for that series only; the default picked again forgets it', (t) async {
    await start(t);
    final a = series('a', category: 'Manhwa'), b = series('b', category: 'Manhwa');
    await read(t, a.chapterOf(a.chapters.first));
    expect(continuous(t), isTrue);

    await t.tapAt(const Offset(187, 417));
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('Continuous'));
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('Left to right').last);
    await t.pump(const Duration(milliseconds: 400));
    expect(continuous(t), isFalse);

    await read(t, a.chapterOf(a.chapters.last));
    expect(continuous(t), isFalse, reason: 'another chapter of the same series');
    await read(t, b.chapterOf(b.chapters.first));
    expect(continuous(t), isTrue, reason: 'another manhwa keeps the default');
    expect(app.settings.s('reader.modeStrip'), 'webtoon');
    expect(app.settings.s('reader.mode'), 'ltr');

    app.settings.pickMode(a.chapterOf(a.chapters.first), 'webtoon');
    expect(app.settings.raw('seriesModes'), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a tall first page opens in continuous scroll, whatever the source calls it', (t) async {
    await start(t);
    late List<FilePage> tall, page;
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      List<FilePage> pages(String name, int w, int h) {
        final f = File('${d.path}/$name.png')..writeAsBytesSync(img.encodePng(img.Image(width: w, height: h)));
        return [for (var i = 0; i < 3; i++) FilePage(f)];
      }

      tall = pages('tall', 80, 400);
      page = pages('page', 100, 142);
    });
    Future<bool> opens(Gallery g, List<FilePage> pages) async {
      await t.pumpWidget(MaterialApp(home: ReaderScreen(g, key: UniqueKey(), pages: pages)));
      for (var i = 0; i < 50 && !continuous(t); i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
      return continuous(t);
    }

    final unknown = series('u'), oel = series('o', category: 'OEL'), manga = series('m', category: 'Manga');
    expect(await opens(unknown.chapterOf(unknown.chapters.first), tall), isTrue);
    expect(await opens(oel.chapterOf(oel.chapters.first), tall), isTrue, reason: 'Atsumaru calls Hand Jumper OEL');
    expect(await opens(manga.chapterOf(manga.chapters.first), page), isFalse);
    app.settings.pickMode(oel.chapterOf(oel.chapters.first), 'ltr', tall: true);
    expect(await opens(oel.chapterOf(oel.chapters.last), tall), isFalse, reason: 'picked in the reader');
    await t.pumpWidget(const SizedBox());
  });

  test('manga opens right to left by its kind, strips keep their own mode, and anything else goes left to right', () {
    final s = Settings();
    for (final (g, tall, mode) in [
      (series('a', category: 'Manga'), null, 'rtl'),
      (series('b', tags: [Tag('type', 'manga')]), false, 'rtl'),
      (series('c', category: 'Doujinshi'), false, 'rtl'),
      (series('d', category: 'Manga'), true, 'webtoon'),
      (series('e', category: 'Manga', tags: [Tag('type', 'manhwa')]), null, 'webtoon'),
      (series('f', category: 'Comic'), false, 'ltr'),
      (series('g'), false, 'ltr'),
    ]) {
      expect(s.modeFor(g, tall: tall), mode, reason: '${g.category} ${g.tags} $tall');
    }
    s.set('reader.mangaKinds', 'comic');
    expect(s.modeFor(series('f', category: 'Comic')), 'rtl');
    expect(s.modeFor(series('a', category: 'Manga')), 'ltr');
  });

  test('a mode picked for one manga is its own, also left to right', () {
    final s = Settings(), a = series('a', category: 'Manga'), b = series('b', category: 'Manga');
    s.pickMode(a, 'ltr');
    expect((s.modeFor(a), s.modeFor(b)), ('ltr', 'rtl'));
    s.pickMode(a, 'rtl');
    expect(s.raw('seriesModes'), isNull);
  });

  test('page fit and two pages are kept for each series, through a restart, an export and a backup', () {
    final s = Settings(), a = series('a'), b = series('b');
    s
      ..pickFit(a, 'width')
      ..pickPages(b.chapterOf(b.chapters.first), 'always');
    void kept(Settings s, String after) {
      expect((s.fitFor(a), s.fitFor(b)), ('width', 'contain'), reason: after);
      expect((s.pagesFor(a), s.pagesFor(b)), ('tablet', 'always'), reason: after);
    }

    kept(s, 'picked');
    kept(Settings()..import(s.export()), 'an import');
    kept(Settings()..fromBackup(s.export(), add: true), 'a backup added');
    kept(Settings()..fromBackup(s.export(), add: false), 'a backup in place');
    s.set('reader.fit', 'height');
    expect((s.fitFor(a), s.fitFor(b)), ('width', 'height'), reason: 'the setting is for the others');
    s.pickFit(a, 'height');
    expect(s.raw('seriesFits'), isNull);
  });

  test('a choice Hon does not know is not used', () {
    final s = Settings()..import({'seriesFits': {'none:a': 'stretch'}, 'seriesPages': 'x', 'seriesModes': {'none:a': 3}});
    final a = series('a');
    expect((s.fitFor(a), s.pagesFor(a), s.modeFor(a)), ('contain', 'tablet', 'ltr'));
    s.pickPages(a, 'never');
    expect(s.pagesFor(a), 'never');
  });

  for (final layout in ['touch', 'desktop']) {
    testWidgets('the reader’s Page fit is for that series only, and a strip has neither it nor Pages ($layout)', (t) async {
      await start(t);
      t.view.physicalSize = layout == 'touch' ? const Size(375, 834) : const Size(1200, 800);
      app.settings.set('ui.layout', layout);
      final a = series('a'), b = series('b'), strip = series('c', category: 'Manhwa');
      final two = layout == 'touch' ? 'Pages' : 'Two pages';
      Future<void> bars() async {
        if (layout == 'touch') {
          await t.tapAt(const Offset(187, 417));
        } else {
          await t.sendKeyEvent(LogicalKeyboardKey.keyM);
        }
        await t.pump(const Duration(milliseconds: 400));
      }

      Finder tool(String name, String phone) => layout == 'touch' ? find.text(phone) : find.byTooltip(name);
      await read(t, a.chapterOf(a.chapters.first));
      await bars();
      await t.tap(tool('Page fit', 'Whole page'));
      await t.pump(const Duration(milliseconds: 400));
      await t.tap(find.text('Fit width').last);
      await t.pump(const Duration(milliseconds: 400));
      expect((app.settings.fitFor(a), app.settings.fitFor(b), app.settings.s('reader.fit')), ('width', 'contain', 'contain'));

      await t.pumpWidget(const SizedBox());
      await read(t, strip.chapterOf(strip.chapters.first));
      await bars();
      expect(layout == 'touch' ? find.text('Rotation') : find.byTooltip('Reading mode'), findsOneWidget, reason: 'the bars are up');
      expect(find.byTooltip('Page fit'), findsNothing);
      expect(find.byTooltip(two), findsNothing);
      expect(find.text('Fit'), findsNothing);
      expect(find.text('One page'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }

  test('a Reading mode picked before manga had its own stays for manga', () {
    final manga = series('a', category: 'Manga');
    String after(Map<String, dynamic> file) => (Settings()..import(file)).modeFor(manga);
    expect(after({'reader.mode': 'vertical', 'settings.version': 2}), 'vertical');
    expect(after({'reader.mode': 'vertical'}), 'vertical');
    expect(after({'reader.mode': 'vertical', 'settings.version': 3}), 'rtl');
    expect(after({'settings.version': 2, 'reader.gap': 4.0}), 'rtl');
    final kept = Settings()..import({'reader.mode': 'vertical', 'settings.version': 2});
    kept.set('reader.modeManga', 'rtl');
    expect((Settings()..import(kept.export())).modeFor(manga), 'rtl', reason: 'chosen since');
  });

  testWidgets('a single gallery’s pick changes the default for its kind', (t) async {
    await start(t);
    final m = Gallery(source: 'none', id: 'm', title: 'Manga one shot', pages: 4, category: 'Manga');
    app.settings.pickMode(m, 'ltr');
    expect((app.settings.s('reader.modeManga'), app.settings.s('reader.mode')), ('ltr', 'ltr'));
    app.settings.set('reader.modeManga', null);
    final g = Gallery(source: 'none', id: 'x', title: 'One shot', pages: 4);
    app.settings.pickMode(g, 'rtl');
    expect(app.settings.s('reader.mode'), 'rtl');
    expect(app.settings.raw('seriesModes'), isNull);
  });
}
