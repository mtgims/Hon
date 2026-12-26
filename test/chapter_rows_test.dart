import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/navigation.dart';
import 'package:material_ui/material_ui.dart';

import 'ui_audit_test.dart' show Site;

void main() {
  testWidgets('unread and started chapters have a dot, read ones have none and are dimmer', (t) async {
    t.view.physicalSize = const Size(400, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hon-rows');
      addTearDown(() => dir.deleteSync(recursive: true));
      app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
      await Directory(app.root).create(recursive: true);
    });
    app.settings
      ..set('ui.layout', 'touch')
      ..set('theme.animations', false)
      ..languageAsked = true
      ..adultAsked = true;
    app.sources['site'] = Site();
    final s = Site.series;
    app.history
      ..markRead([s.chapterOf(s.chapters[9])])
      ..record(s.chapterOf(s.chapters[10]), 4);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.keys[nav.current]!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(s)));
    await t.pumpAndSettle();

    Rect at(Chapter c) => t.getRect(find.text(c.label));
    Color? color(Chapter c) => t.widget<Text>(find.text(c.label)).style!.color;
    final marks = find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Unread');
    final dots = [for (var i = 0; i < marks.evaluate().length; i++) t.getCenter(marks.at(i)).dy];
    bool dotted(Chapter c) => dots.any((y) => y > at(c).top - 6 && y < at(c).bottom + 24);
    final [read, started, unread] = s.chapters.sublist(9, 12);
    expect([dotted(read), dotted(started), dotted(unread)], [false, true, true]);
    expect({at(read).left, at(started).left, at(unread).left}, hasLength(1), reason: 'no title moves when it is read');
    expect(color(read), isNot(color(unread)));
    expect(find.textContaining('Page 5 of 18', findRichText: true), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });
}
