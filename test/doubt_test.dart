import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/doubt.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/unchecked_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'new_chapters_test.dart' show start;

Gallery title(String name, Iterable<int> numbers, {String id = '1', String prefix = 'c'}) => Gallery(
    source: 'site',
    id: id,
    title: name,
    kind: 'series',
    thumb: '',
    chapters: [for (final n in numbers) Chapter(id: '$prefix$n', title: '', number: n.toDouble(), pages: 4)]);

List<int> upTo(int n) => [for (var i = 1; i <= n; i++) i];

class Site extends Source {
  Gallery Function(String id) says;
  final asked = <String>[];
  Site(this.says);
  @override
  String get id => 'site';
  @override
  String get name => 'Site';
  @override
  bool get signedIn => false;
  @override
  bool get hasFavorites => false;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    asked.add(g.id);
    return says(g.id);
  }
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  Doubt? doubt(Gallery now, {required int known}) => Doubt.of(title('Alpha', const []), title('', upTo(known)).chapters, now);

  test('most chapters gone is doubted, a few or half are not', () {
    expect(doubt(title('Alpha', upTo(1)), known: 1513), isNotNull);
    expect(doubt(title('Alpha', upTo(15)), known: 200), isNotNull);
    expect(doubt(title('Alpha', upTo(10)), known: 20), isNull);
    expect(doubt(title('Alpha', upTo(1)), known: 4), isNull, reason: 'a short series cut to its first chapter happens');
  });

  test('another title is doubted only when the chapters go with it', () {
    expect(doubt(title('Feliz', const []), known: 2), isNotNull);
    expect(doubt(title('Beta', upTo(40)), known: 40), isNull, reason: 'a site renames a title');
    expect(doubt(title('ALPHA!', const []), known: 2), isNull);
  });

  Future<Site> library(WidgetTester t, {int chapters = 30}) async {
    await start(t);
    final site = Site((id) => title('Alpha', upTo(chapters), id: id));
    app.sources['site'] = site;
    await t.runAsync(() async {
      app.shelf.add(title('Alpha', upTo(chapters)));
      expect(await app.shelf.chaptersOf('site:1'), hasLength(chapters));
    });
    return site;
  }

  List<int> ids(List<Chapter> l) => [for (final c in l) c.number!.toInt()];

  testWidgets('a check keeps the title and its chapters, says so, and a good answer clears it', (t) async {
    final site = await library(t);
    site.says = (id) => title('Feliz Ano Nuevo', [1], id: id, prefix: 'x');
    await t.runAsync(() async {
      expect(await app.checkUpdates(), 0);
      expect(app.shelf['site:1']!.gallery.title, 'Alpha');
      expect(ids(await app.shelf.chaptersOf('site:1')), upTo(30));
      expect(app.shelf.unchecked['site:1']!.code, 'doubt');
      expect(app.shelf.unanswered, isFalse);
    });
    await t.pumpWidget(const MaterialApp(home: UncheckedScreen()));
    expect(find.textContaining('Most chapters missing from its answer'), findsOneWidget);
    await t.runAsync(() async {
      site.says = (id) => title('Alpha', upTo(31), id: id);
      expect(await app.checkUpdates(), 1);
      expect(app.shelf.unchecked, isEmpty);
      expect(app.shelf.doubtOf('site:1'), isNull);
    });
  });

  testWidgets('new addresses for every chapter are no reason for doubt', (t) async {
    final site = await library(t);
    site.says = (id) => title('Alpha', upTo(30), id: id, prefix: 'new');
    await t.runAsync(() async {
      expect(await app.checkUpdates(), 0);
      expect(app.shelf.unchecked, isEmpty);
      expect((await app.shelf.chaptersOf('site:1')).first.id, 'new1');
    });
  });

  testWidgets('a source that answers so three times in a row is left alone', (t) async {
    final site = await library(t);
    await t.runAsync(() async {
      for (var i = 2; i <= 6; i++) {
        app.shelf.add(title('Alpha', upTo(30), id: '$i'));
      }
      site.says = (id) => title('Feliz', [1], id: id, prefix: 'x');
      await app.checkUpdates();
    });
    expect(site.asked.length, 3);
  });

  testWidgets("the title's page keeps its chapters and takes the site's only when told to", (t) async {
    final site = await library(t);
    site.says = (id) => title('Alpha', [30], id: id);
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: DetailScreen(app.shelf['site:1']!.gallery)));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await t.pump();
    expect(find.text('Site sent 1 of 30 chapters. The ones from before are kept.'), findsOneWidget);
    expect(app.series.known('site:1')!.chapters.length, 30);
    await t.runAsync(() async {
      await t.tap(find.text('Use it anyway'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(ids(await app.shelf.chaptersOf('site:1')), [30]);
    });
    await t.pump();
    expect(find.text('Use it anyway'), findsNothing);
    await t.runAsync(() async {
      expect(await app.checkUpdates(), 0);
      expect(app.shelf.unchecked, isEmpty, reason: 'what the user took is what later answers are compared with');
    });
  });

  for (final n in [30, 1513]) {
    testWidgets("the title's page lists the $n chapters that are kept", (t) async {
      await start(t);
      app.sources['site'] = Site((id) => title('Alpha', [1, 2], id: id));
      app.shelf.add(title('Alpha', upTo(n)));
      await t.pumpWidget(MaterialApp(home: DetailScreen(app.shelf['site:1']!.gallery)));
      await t.pumpAndSettle();
      expect(find.text('Site sent 2 of $n chapters. The ones from before are kept.'), findsOneWidget);
      expect(app.series.known('site:1')?.chapters.length, n);
      expect(find.text('No chapters yet', skipOffstage: false), findsNothing);
    });
  }

  testWidgets('downloading a series from a made-up answer fails and queues nothing', (t) async {
    final site = await library(t);
    site.says = (id) => title('Feliz', [1, 2], id: id, prefix: 'x');
    await t.runAsync(() async {
      app.downloads.add(title('Alpha', const []));
      for (var i = 0; i < 100 && app.downloads.tasks.every((x) => x.status != DlStatus.failed); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    expect([for (final x in app.downloads.tasks) (x.status, x.gallery.title)], [(DlStatus.failed, 'Alpha')]);
    expect(app.downloads.tasks.single.error, contains('another title, “Feliz”'));
  });
}
