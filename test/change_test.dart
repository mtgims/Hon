import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/change.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/widgets.dart' show Watch;
import 'package:material_ui/material_ui.dart';

import 'app_test.dart' show fresh;

void main() {
  group('settings parts', () {
    test('a setting tells its own listeners and its group, and no one else', () {
      final s = Settings();
      final heard = <String>[];
      for (final k in ['theme.mode', 'theme.', 'reader.', 'dl.retries']) {
        s.part(k).addListener(() => heard.add(k));
      }
      s.set('theme.mode', 'light');
      expect(heard, ['theme.mode', 'theme.']);
      heard.clear();
      s.set('dl.retries', 5.0);
      expect(heard, ['dl.retries']);
    });

    test('setting the value a setting already has tells nobody, lists and maps compared by content', () {
      final s = Settings();
      var told = 0;
      s.addListener(() => told++);
      s.set('dl.retries', 3.0); // the default
      s.set('browse.languages', ['en', 'es']);
      expect(told, 1);
      s.set('browse.languages', ['en', 'es']);
      s.setKeys('app.selectAll', ['Ctrl+A']); // the default
      expect(told, 1);
    });

    test('resetting a group tells only the settings it put back', () {
      final s = Settings()
        ..set('theme.mode', 'light')
        ..set('search.parallel', 20.0);
      final heard = <String>[];
      s.part('theme.').addListener(() => heard.add('theme.'));
      s.part('search.').addListener(() => heard.add('search.'));
      s.resetGroup('Search');
      expect(heard, ['search.']);
      expect(s.s('theme.mode'), 'light');
    });

    test('a chapter filter setting moves the chapters part, other settings do not', () {
      final s = Settings();
      final before = s.versionOf(Settings.chapterPart);
      s.set('ui.whatsNew', '9.9.9');
      expect(s.versionOf(Settings.chapterPart), before);
      s.set('chapters.onePerNumber', false);
      expect(s.versionOf(Settings.chapterPart), isNot(before));
    });
  });

  group('Derived', () {
    test('works its value out again only when one of its parts moves', () {
      final s = Settings();
      var runs = 0;
      final d = Derived(() {
        runs++;
        return s.s('theme.mode');
      }, on: [s.part('theme.')]);
      expect(d.value, 'dark');
      s.set('dl.retries', 5.0);
      expect((d.value, runs), ('dark', 1));
      s.set('theme.mode', 'light');
      expect((d.value, runs), ('light', 2));
    });

    test('in debug builds, reading a setting it does not listen to is an error', () {
      final s = Settings();
      final d = Derived(() => s.b('ui.hideBars'), on: [s.part('theme.')]);
      expect(() => d.value, throwsA(isA<AssertionError>().having((e) => '${e.message}', 'message', contains('ui.hideBars'))));
    });
  });

  group('Watch', () {
    testWidgets('rebuilds for its parts only, and while not shown waits, then catches up once', (t) async {
      final s = Settings();
      var builds = 0;
      final shown = ValueNotifier(true);
      await t.pumpWidget(ValueListenableBuilder(
        valueListenable: shown,
        builder: (_, on, _) => TickerMode(
          enabled: on,
          child: Watch(
            on: [s.part('reader.')],
            builder: (_, _) {
              builds++;
              return Text(s.s('reader.mode'), textDirection: TextDirection.ltr);
            },
          ),
        ),
      ));
      expect(builds, 1);
      s.set('dl.retries', 5.0);
      await t.pump();
      expect(builds, 1);
      s.set('reader.mode', 'webtoon');
      await t.pump();
      expect((builds, find.text('webtoon').evaluate().length), (2, 1));

      shown.value = false;
      await t.pump();
      final hidden = builds;
      s.set('reader.mode', 'paged');
      s.set('reader.mode', 'rtl');
      await t.pump();
      expect(builds, hidden);
      shown.value = true;
      await t.pump();
      expect(builds, hidden + 1);
      expect(find.text('rtl'), findsOneWidget);
    });

    testWidgets('in debug builds, a builder that reads a setting it does not listen to fails', (t) async {
      final s = Settings();
      await t.pumpWidget(Watch(on: [s.part('reader.')], builder: (_, _) => Text(s.s('theme.mode'), textDirection: TextDirection.ltr)));
      expect('${t.takeException()}', contains('theme.mode'));
    });
  });

  testWidgets('a setting the app root does not use leaves it alone', (t) async {
    await t.runAsync(() async => app = await fresh(persist: false));
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    MaterialApp root() => t.widget<MaterialApp>(find.byType(MaterialApp));
    final before = root();
    app.settings.set('dl.retries', 5.0);
    await t.pump();
    expect(identical(root(), before), isTrue);
    app.settings.set('theme.mode', 'light');
    await t.pump();
    expect(root().themeMode, ThemeMode.light);
    await t.pumpWidget(const SizedBox());
  });
}
