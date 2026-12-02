import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/license_text.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:material_ui/material_ui.dart';

const apache = '''
                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of.
''';

const bsd = '''
Copyright 2015, the Dart project authors.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above
      copyright notice, this list of conditions and the following
      disclaimer in the documentation and/or other materials provided
      with the distribution.
''';

const gpl = '''
                    GNU GENERAL PUBLIC LICENSE
                       Version 3, 29 June 2007

                            Preamble

  The GNU General Public License is a free, copyleft license for
software and other kinds of works.

  Developers that use the GNU GPL protect your rights with two steps:
(1) assert copyright on the software, and (2) offer you this License
giving you legal permission to copy, distribute and/or modify it.
''';

Future<void> start(WidgetTester t, String layout, Size size) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    settingsCategory.value = null;
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', layout)
    ..set('theme.animations', false)
    ..nav = ['settings', 'library'];
}

/// About › Licenses…, then waits for the list (loading reads assets).
Future<void> openLicenses(WidgetTester t) async {
  await t.pumpWidget(const ReaderApp());
  await t.pump();
  openSettings('About');
  await t.pumpAndSettle();
  await t.ensureVisible(find.text('Licenses…'));
  await t.tap(find.text('Licenses…'));
  for (var i = 0; i < 200 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
    await t.pump();
  }
  await t.pumpAndSettle();
}

void main() {
  group('license paragraphs', () {
    test('Apache: sentences stay whole when continuation lines are indented deeper', () {
      final p = licenseParagraphs(apache);
      expect(p.take(3).every((x) => x.centered), isTrue);
      expect(p[0].text, 'Apache License');
      expect(p[1].opens, isFalse); // right under the title
      final grant = p.firstWhere((x) => x.text.startsWith('2. Grant'));
      expect(grant.text, endsWith('prepare Derivative Works of.'));
      expect(grant.text, contains('conditions of this License, each'));
      final def = p.firstWhere((x) => x.text.startsWith('"License"'));
      expect(def.indent, greaterThan(grant.indent));
    });

    test('BSD: each bullet is one paragraph, indented, packed together', () {
      final p = licenseParagraphs(bsd);
      expect(p.map((x) => x.text.substring(0, 12)).toList(),
          ['Copyright 20', 'Redistributi', '* Redistribu', '* Redistribu']);
      expect(p[1].text, endsWith('conditions are met:'));
      expect(p[2].text, endsWith('the following disclaimer.'));
      expect(p[2].indent, 1);
      expect(p[3].opens, isFalse);
    });

    test('GPL: a first-line indent is not a block indent', () {
      final p = licenseParagraphs(gpl);
      expect(p.where((x) => x.centered).map((x) => x.text), ['GNU GENERAL PUBLIC LICENSE', 'Version 3, 29 June 2007', 'Preamble']);
      final body = p.where((x) => !x.centered).toList();
      expect(body.every((x) => x.indent == 0), isTrue, reason: '$body');
      expect(body[0].text, 'The GNU General Public License is a free, copyleft license for software and other kinds of works.');
      expect(body[1].text, endsWith('with two steps:'));
      expect(body[2].text, startsWith('(1) assert'));
    });

    test('short lines stay apart; long unwrapped lines are paragraphs; CRLF', () {
      final p = licenseParagraphs('Copyright 2010 A\r\nCopyright 2011 B\r\n\r\n${'x' * 300}\n${'y' * 200}\n');
      expect(p.map((x) => x.text.substring(0, 6)), ['Copyri', 'Copyri', 'xxxxxx', 'yyyyyy']);
      expect(licenseParagraphs('  \n\n'), isEmpty);
    });
  });

  group('licenses page', () {
    setUp(() => LicenseRegistry.addLicense(() => Stream.fromIterable([
          const LicenseEntryWithLineBreaks(['zeta_pkg'], bsd),
          const LicenseEntryWithLineBreaks(['alpha_pkg', 'zeta_pkg'], apache),
        ])));
    tearDown(LicenseRegistry.reset);

    testWidgets('desktop 1400: Hon first and shown, search, pick a package, back', (t) async {
      await start(t, 'desktop', const Size(1400, 900));
      await openLicenses(t);
      expect(find.text('Licenses'), findsOneWidget);
      expect(find.text('GNU GENERAL PUBLIC LICENSE'), findsOneWidget);
      expect(find.textContaining('Copyright (C) 2026 Hon contributors'), findsOneWidget);
      await t.enterText(find.widgetWithText(TextField, 'Search packages'), 'zeta');
      await t.pumpAndSettle();
      expect(find.text('alpha_pkg'), findsNothing);
      await t.tap(find.text('zeta_pkg'));
      await t.pumpAndSettle();
      expect(find.text('License 2 of 2'), findsOneWidget);
      expect(find.textContaining('2. Grant of Copyright License. Subject to the terms and conditions of this License'), findsOneWidget);
      await t.enterText(find.widgetWithText(TextField, 'Search packages'), 'nothing like this');
      await t.pumpAndSettle();
      expect(find.text('No package matches'), findsOneWidget);
      await t.tap(find.byTooltip(RegExp('^Back')));
      await t.pumpAndSettle();
      expect(find.text('Licenses…'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    for (final (layout, size) in [('desktop', const Size(640, 800)), ('touch', const Size(375, 834))]) {
      testWidgets('$layout ${size.width.toInt()}: list, then one package, back to the list, back out', (t) async {
        await start(t, layout, size);
        await openLicenses(t);
        expect(find.text('alpha_pkg'), findsOneWidget);
        expect(find.text('GNU GENERAL PUBLIC LICENSE'), findsNothing);
        await t.tap(find.text('alpha_pkg'));
        await t.pumpAndSettle();
        expect(find.text('Apache License'), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('zeta_pkg'), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('Licenses…'), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }
  });
}
