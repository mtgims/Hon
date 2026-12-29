import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> start(WidgetTester t, {List<DlStatus> tasks = const []}) async {
    t.view.physicalSize = const Size(1400, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    });
    app.settings
      ..set('ui.layout', 'desktop')
      ..set('ui.languageAsked', true)
      ..set('bl.adultAsked', true)
      ..set('theme.animations', false);
    for (final (i, s) in tasks.indexed) {
      app.downloads.tasks.add(DlTask(Gallery(source: 'gone', id: '$i', title: 'T$i', pages: 3), s));
    }
    await t.pumpWidget(const ReaderApp());
    await t.pump();
  }

  /// The window is closed; the answer once Hon has one.
  List<AppExitResponse> close(WidgetTester t) {
    final said = <AppExitResponse>[];
    t.binding.handleRequestAppExit().then(said.add);
    return said;
  }

  Future<void> wait(WidgetTester t) async {
    for (var i = 0; i < 5; i++) {
      // Saving before it asks does real work.
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('closing Hon asks while downloads run or wait, once, and quits only on Quit', (t) async {
    await start(t, tasks: [DlStatus.running, DlStatus.queued, DlStatus.failed, DlStatus.paused]);
    final first = close(t);
    await wait(t);
    expect(find.text("2 downloads aren't finished"), findsOneWidget);
    expect(first, isEmpty);
    final again = close(t);
    await wait(t);
    expect(again, [AppExitResponse.cancel]);
    expect(find.byType(AlertDialog), findsOneWidget);
    await t.tap(find.text('Keep downloading'));
    await wait(t);
    expect(first, [AppExitResponse.cancel]);

    final last = close(t);
    await wait(t);
    await t.tap(find.text('Quit'));
    await wait(t);
    expect(last, [AppExitResponse.exit]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('closing Hon asks nothing with nothing going on, or when told not to', (t) async {
    await start(t, tasks: [DlStatus.paused, DlStatus.failed]);
    final idle = close(t);
    await wait(t);
    expect(idle, [AppExitResponse.exit]);

    app.downloads.tasks.add(DlTask(Gallery(source: 'gone', id: '9', title: 'T9', pages: 3), DlStatus.running));
    app.settings.set('dl.askQuit', false);
    final off = close(t);
    await wait(t);
    expect(off, [AppExitResponse.exit]);
    expect(find.byType(AlertDialog), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
