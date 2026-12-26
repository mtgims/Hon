import 'package:flutter/gestures.dart' show kDoubleTapTimeout, kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/work.dart';
import 'package:hon/main.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/beside.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/shell.dart' show Sidebar, sections;
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show FolderSource, start;

class _Site extends FolderSource {
  _Site(super.id);
  final queries = <String>[];
  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async {
    queries.add(query);
    return ResultPage([for (final n in ['One', 'Two']) Gallery(source: id, id: n, title: '$id $n', pages: 3)]);
  }

  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async => favorites();
}

void main() {
  Finder panel(String text) => find.descendant(of: find.byType(PickedBody), matching: find.text(text));
  Finder card(String title) => find.descendant(of: find.byType(GalleryCard), matching: find.text(title));
  Finder side(String text) => find.descendant(of: find.byType(Sidebar), matching: find.text(text));

  Future<void> open(WidgetTester t, String section, List<String> sites, {Size size = const Size(1400, 860), List<FeedTab> feeds = const []}) async {
    await start(t, size: size);
    addTearDown(() => t.pumpWidget(const SizedBox()));
    app.sources
      ..clear()
      ..addAll({for (final s in sites) s: _Site(s)});
    app.settings
      ..nav = [...sections.keys]
      ..tabs = feeds;
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.go(section);
    await t.pumpAndSettle();
  }

  testWidgets('a click in Favorites shows the title beside the covers', (t) async {
    await open(t, 'favorites', ['a']);
    expect(panel('a One'), findsOneWidget);
    await t.tap(card('a Two'));
    await t.pump(kDoubleTapTimeout);
    await t.pumpAndSettle();
    expect(panel('a Two'), findsOneWidget);
  });

  testWidgets('what was typed to search stays when the window is made narrower', (t) async {
    await open(t, 'favorites', ['a', 'b']);
    final field = find.descendant(of: find.byType(Pane), matching: find.byType(TextField));
    await t.enterText(field, 'cats');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect((app.sources['a']! as _Site).queries.last, 'cats');
    t.view.physicalSize = const Size(700, 860);
    await t.pumpAndSettle();
    expect(t.widget<TextField>(field).controller!.text, 'cats');
    expect(t.takeException(), isNull);
  });

  testWidgets('the sites are beside the title, in a menu when there are too many', (t) async {
    await open(t, 'favorites', ['a', 'b'], size: const Size(1900, 860));
    expect(find.byType(SwitchHeading<String>), findsOneWidget);
    expect(find.descendant(of: find.byType(SwitchHeading<String>), matching: find.byType(MenuButton)), findsNothing);
    await t.tap(find.text('Folders b'));
    await t.pumpAndSettle();
    expect(panel('b One'), findsOneWidget);

    await t.pumpWidget(const SizedBox());
    await open(t, 'favorites', [for (var i = 0; i < 9; i++) 's$i'], size: const Size(1900, 860));
    await t.tap(find.descendant(of: find.byType(SwitchHeading<String>), matching: find.byType(MenuButton)));
    await t.pumpAndSettle();
    await t.tap(find.text('Folders s7').last);
    await t.pumpAndSettle();
    expect(panel('s7 One'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('a feed is added, duplicated and moved from the sidebar', (t) async {
    await open(t, 'feeds', ['a'], feeds: [FeedTab('First', 'a', SearchQuery())]);
    expect(side('Add a feed'), findsOneWidget);
    await t.tap(side('First'), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Duplicate'));
    await t.pumpAndSettle();
    expect(app.settings.tabs.map((f) => f.name), ['First', 'First copy']);
    await t.tap(side('First'), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Move down'));
    await t.pumpAndSettle();
    expect(app.settings.tabs.map((f) => f.name), ['First copy', 'First']);
  });
}
