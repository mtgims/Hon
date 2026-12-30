import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/gallery_card.dart' show deleteItem;
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/shell.dart' show Shell;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'support/local_files.dart';

void main() {
  for (final layout in ['touch', 'desktop']) {
    testWidgets('a deleted title goes at once, comes back with Undo, and is off the disk after it ($layout)', (t) async {
      late Directory dir;
      t.view.physicalSize = layout == 'touch' ? const Size(400, 860) : const Size(1400, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('hon-delete-ui');
        cbz(p.join(dir.path, 'Comics', 'Akira.cbz'));
        cbz(p.join(dir.path, 'Comics', 'Rain.cbz'));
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
      final file = File(p.join(dir.path, 'Comics', 'Akira.cbz'));
      List<String> titles() => [for (final i in app.library.items) i.gallery.title]..sort();

      Future<void> delete() async {
        deleteItem(t.element(find.byType(Shell)), app.library.items.singleWhere((i) => i.gallery.title == 'Akira')).ignore();
        await t.pumpAndSettle();
        await t.tap(find.text('Delete'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        expect(titles(), ['Rain']);
        expect(find.text('Deleted 1 title'), findsOneWidget);
        expect(file.existsSync(), isTrue);
      }

      await delete();
      await t.tap(find.text('Undo'));
      await t.pump(const Duration(seconds: 10));
      await t.pumpAndSettle();
      expect([titles(), file.existsSync()], [['Akira', 'Rain'], true]);

      await delete();
      await t.pump(const Duration(seconds: 7));
      await t.pumpAndSettle();
      expect(find.text('Undo'), findsNothing);
      for (var i = 0; i < 100 && file.existsSync(); i++) {
        await t.pump(const Duration(milliseconds: 200));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      expect([titles(), file.existsSync()], [['Rain'], false]);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 31));
    });
  }
}
