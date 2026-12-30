import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/downloads_screen.dart' show DownloadsHeading;
import 'package:hon/ui/navigation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'support/local_files.dart';

void main() {
  for (final layout in ['touch', 'desktop']) {
    testWidgets("the library's drive taken out, looked for, back, and its folder used empty ($layout)", (t) async {
      late Directory dir;
      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 150 && !done(); i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(done(), isTrue);
        await t.pump(const Duration(milliseconds: 400));
      }

      t.view.physicalSize = layout == 'touch' ? const Size(400, 860) : const Size(1400, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('hon-away-ui');
        for (final name in ['Akira', 'Rain']) {
          cbz(p.join(dir.path, 'Comics', '$name.cbz'), pages: 2);
        }
        app = await App.create(dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'Comics'), secrets: Secrets(null), persist: false);
        await app.library.known();
      });
      addTearDown(() => dir.deleteSync(recursive: true));
      app.settings
        ..set('ui.layout', layout)
        ..set('theme.motion', 'off')
        ..languageAsked = true;
      app.shelf.addAll([for (final i in app.library.items) i.gallery]);
      await t.pumpWidget(const ReaderApp());
      nav.go('library');
      await t.pumpAndSettle();
      final said = 'Not connected: ${p.join(dir.path, 'Comics')}', comics = Directory(p.join(dir.path, 'Comics'));
      expect(find.text(said), findsNothing);

      final away = comics.renameSync(p.join(dir.path, 'away'));
      await t.runAsync(app.library.look);
      await t.pumpAndSettle();
      // On a computer also in the panel beside the list.
      expect(find.text(said), findsNWidgets(layout == 'touch' ? 1 : 2));
      expect(find.text('Akira'), findsWidgets);
      expect(find.byIcon(Icons.link_off), findsNWidgets(layout == 'touch' ? 3 : 4));

      await t.tap(find.text('Look again'));
      await until(() => find.text(said).evaluate().length == 2);
      await t.pump(const Duration(seconds: 7));
      await t.pumpAndSettle();

      nav.go('downloads');
      await t.pumpAndSettle();
      expect(find.text(said), findsWidgets);
      // The queue says why nothing starts, on a wide window beside its switch.
      nav.downloadsView.value = 'queue';
      for (final width in layout == 'desktop' ? [2200.0, 1400.0, 940.0] : [400.0]) {
        t.view.physicalSize = Size(width, 900);
        await t.pumpAndSettle();
        expect(find.byType(DownloadsHeading), width == 2200 ? findsOneWidget : findsNothing);
        expect(find.text(said).hitTestable(), findsOneWidget, reason: '$width wide');
      }
      t.view.physicalSize = layout == 'desktop' ? const Size(1400, 900) : const Size(400, 860);
      nav.go('library');
      await t.pumpAndSettle();

      away.renameSync(comics.path);
      await t.tap(find.text('Look again'));
      await until(() => find.text(said).evaluate().isEmpty);
      expect(find.byIcon(Icons.link_off), findsNothing);

      comics.renameSync(p.join(dir.path, 'away'));
      await t.runAsync(app.library.look);
      await t.pumpAndSettle();
      await t.tap(find.text('Use it empty'));
      await until(() => app.library.items.isEmpty && app.library.away == null);
      expect(find.text(said), findsNothing);
      expect(comics.listSync(), isEmpty);
      expect(Directory(p.join(dir.path, 'away')).listSync(), hasLength(2));
      await t.runAsync(app.library.scan);
      await t.runAsync(app.library.look);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 7));
    });
  }
}
