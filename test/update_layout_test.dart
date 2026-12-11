import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/changelog.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/updates.dart';
import 'package:hon/ui/about_screen.dart';
import 'package:hon/ui/updates_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;

class _Target extends UpdateTarget {
  @override
  String? get asset => 'hon.bin';
  @override
  Future<String?> blocked() async => null;
  @override
  Future<String?> tidy(String current) async => null;
  @override
  Future<File> downloadFile() async => File('${Directory.systemTemp.path}/hon-never-written.bin');
  @override
  Future<void> prepare(File file, UpdateManifest m) async {}
  @override
  Future<bool> silent() async => false;
  @override
  Future<bool> metered() async => false;
  @override
  bool get onClose => false;
  @override
  Future<String?> install({required bool restart}) async => null;
}

void main() {
  for (final width in [1400.0, 360.0]) {
    testWidgets('a new version offers its download, then its progress, beside the version at ${width.round()} px', (t) async {
      await start(t, layout: width > 600 ? 'desktop' : 'touch', size: Size(width, 800));
      final u = app.updates = Updater(Net(), app.settings, _Target())
        ..current = '1.0.0'
        ..offer = UpdateManifest('1.1.0', null, [], {'hon.bin': const UpdateFile('hon.bin', '', 50 << 20)})
        ..phase = UpdatePhase.available;
      await t.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: UpdatesPage()))));
      final version = t.getRect(find.text('Version 1.0.0'));
      final download = find.widgetWithText(FilledButton, 'Download and install');
      expect(download, findsOneWidget);
      if (width > 600) expect(t.getRect(download).left, greaterThan(version.right), reason: 'beside the version');
      expect(t.getRect(download).bottom, lessThan(t.getRect(find.text("What's new in 1.1.0").first).top),
          reason: 'above the changes');

      u
        ..phase = UpdatePhase.downloading
        ..done = 10 << 20
        ..total = 50 << 20;
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: UpdatesPage()))));
      expect(download, findsNothing);
      final bar = t.getRect(find.byType(LinearProgressIndicator));
      expect(bar.top, lessThan(t.getRect(find.textContaining("What's new in 1.1.0").first).top), reason: 'above the changes');
      expect(bar.left, greaterThan(width / 2), reason: 'beside the version');
      final help = t.getRect(find.text('Downloading · 10.0 of 50.0 MB · 20%'));
      expect(bar.center.dy, inInclusiveRange(version.top, help.bottom), reason: 'beside the version');
      expect(t.takeException(), isNull);
    });
  }

  testWidgets("What's new keeps its three buttons in one row on a narrow phone with large text", (t) async {
    await start(t, layout: 'touch', size: const Size(360, 780));
    final r = Release('1.1.0', null, [ChangeGroup('Added', ['Something new'])]);
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)), child: child!),
      home: Builder(builder: (context) => Scaffold(body: Center(child: WhatsNewDialog('1.1.0', [r])))),
    ));
    final tops = {for (final label in ["Don't show again", 'View more', 'Close']) label: t.getRect(find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)).first)};
    final row = tops.values.first;
    for (final b in tops.values) {
      expect(b.center.dy, closeTo(row.center.dy, 1));
    }
    expect(tops['Close']!.left, greaterThan(tops['View more']!.right));
    expect(tops['View more']!.left, greaterThan(tops["Don't show again"]!.right));
    expect(t.takeException(), isNull);
  });
}
