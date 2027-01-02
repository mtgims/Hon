import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The dependency rules of CLAUDE.md §3 and CONTRIBUTING.md, read from the import lines.

final _importRe = RegExp(r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''', multiLine: true);

/// Every Dart file under [dir] with what it imports: `lib/…` for Hon's own files, the URI for
/// the rest.
Map<String, List<String>> imports(String dir) => {
      for (final f in Directory(dir).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        f.path: [
          for (final m in _importRe.allMatches(f.readAsStringSync()))
            if (m[1]!.startsWith('package:hon/'))
              'lib/${m[1]!.substring(12)}'
            else if (!m[1]!.contains(':'))
              File(f.path).parent.uri.resolve(m[1]!).toFilePath()
            else
              m[1]!,
        ],
    };

bool _inside(String path, String dir) => path.startsWith('$dir/');

/// The method body that starts at [at] (its `{`, or the `>` of `=>`): up to the matching brace,
/// or for an arrow body up to the `;` that ends it outside brackets.
String _body(String text, int at) {
  var depth = 0;
  final arrow = text[at] == '>';
  for (var i = at; i < text.length; i++) {
    final c = text[i];
    if (c == '{' || c == '(' || c == '[') depth++;
    if (c == '}' || c == ')' || c == ']') {
      depth--;
      if (!arrow && depth == 0) return text.substring(at, i + 1);
    }
    if (arrow && c == ';' && depth == 0) return text.substring(at, i + 1);
  }
  return text.substring(at);
}

// dart:ui is the engine's (sizes, locales, codecs), not the widgets'.
bool _flutterBeyondFoundation(String uri) =>
    uri.startsWith('package:material_ui/') ||
    (uri.startsWith('package:flutter/') && uri != 'package:flutter/foundation.dart');

List<String> broken(Map<String, List<String>> graph, bool Function(String file, String import) bad, String why) => [
      for (final MapEntry(key: file, value: list) in graph.entries)
        for (final i in list)
          if (bad(file, i)) '$file imports $i: $why',
    ];

void main() {
  final lib = imports('lib');

  test('core, extensions and sources never import the UI', () {
    expect(
        broken(lib, (f, i) => !_inside(f, 'lib/ui') && f != 'lib/main.dart' && (_inside(i, 'lib/ui') || i == 'lib/main.dart'),
            'only lib/ui and lib/main.dart may use the UI. Move what core needs out of lib/ui, or pass it in as a parameter'),
        isEmpty);
  });

  test('of core, only the composition root imports the extensions', () {
    expect(
        broken(lib, (f, i) => _inside(f, 'lib/core') && f != 'lib/core/app.dart' && _inside(i, 'lib/extensions'),
            'lib/core/app.dart wires the extensions in; other core code takes what it needs as a parameter'),
        isEmpty);
  });

  test('native glue stays in lib/platform, which only the UI and main wire in', () {
    expect(
        broken(lib, (f, i) => (_inside(f, 'lib/core') || _inside(f, 'lib/extensions') || _inside(f, 'lib/sources')) && _inside(i, 'lib/platform'),
            'core, extensions and sources reach the platform through an interface (WebPages) handed to them'),
        isEmpty);
    expect(broken(lib, (f, i) => _inside(f, 'lib/platform') && (_inside(i, 'lib/ui') || i == 'lib/main.dart'), 'the platform knows nothing of screens'),
        isEmpty);
  });

  test('only the UI reaches the global app', () {
    expect(
        broken(lib, (f, i) => !_inside(f, 'lib/ui') && f != 'lib/main.dart' && f != 'lib/core/app.dart' && i == 'lib/core/app.dart',
            'core, extensions and sources take the services they need as parameters'),
        isEmpty);
  });

  test('core, extensions and sources use Flutter only through foundation', () {
    // Platform channels for updates.
    const allowed = {'lib/core/updates.dart'};
    expect(
        broken(
            lib,
            (f, i) => (_inside(f, 'lib/core') || _inside(f, 'lib/extensions') || _inside(f, 'lib/sources')) && !allowed.contains(f) && _flutterBeyondFoundation(i),
            'beyond package:flutter/foundation.dart is the UI\'s; keep this logic plain Dart'),
        isEmpty);
  });

  test('the packages never import the app, nor Flutter', () {
    for (final p in Directory('packages').listSync().whereType<Directory>().where((d) => Directory('${d.path}/lib').existsSync())) {
      expect(
          broken(imports('${p.path}/lib'), (f, i) => i.startsWith('lib/') || i.contains('/lib/core/') || i.contains('/lib/ui/') || i.startsWith('package:flutter') || i.startsWith('package:material_ui') || i == 'dart:ui',
              'packages are plain Dart and know nothing of Hon; pass what they need in'),
          isEmpty,
          reason: p.path);
    }
  });

  test('screens get series pages through SeriesPages, never from the source', () {
    final direct = RegExp(r'\.(detail|detailInParts)\(');
    final found = [
      for (final f in Directory('lib/ui').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        for (final (i, line) in f.readAsLinesSync().indexed)
          if (direct.hasMatch(line) && !line.trimLeft().startsWith('//')) '${f.path}:${i + 1}: $line',
    ];
    expect(found, isEmpty, reason: 'one request for everyone who asks, and the reader learns what comes next');
  });

  test('screens leave the search under other names and the grouping of copies to the search sessions', () {
    final work = RegExp(r'\b(CopyLoader|NameSearch|VersionGrouping|groupVersions|groupFacts|groupWith)\b');
    final found = [
      for (final f in Directory('lib/ui').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        for (final (i, line) in f.readAsLinesSync().indexed)
          if (work.hasMatch(line) && !line.trimLeft().startsWith('//')) '${f.path}:${i + 1}: $line',
    ];
    expect(found, isEmpty, reason: 'SearchSession, CompareSession and LibraryMove work them out once per batch; a build does it on every frame');
  });

  test('no build method makes or starts a search session', () {
    final starts = RegExp(r'\b(SearchSession|CompareSession|LibraryMove)\(|\b_?session\??\.start\(');
    final found = <String>[];
    for (final f in Directory('lib/ui').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final text = f.readAsStringSync();
      for (final m in RegExp(r'Widget (build|_build\w*)\([^)]*\)\s*(\{|=>)').allMatches(text)) {
        final body = _body(text, m.end - 1);
        for (final hit in starts.allMatches(body)) {
          found.add('${f.path}: ${m[1]}: ${hit[0]}');
        }
      }
    }
    expect(found, isEmpty, reason: 'a build runs every time it is drawn: sessions are made and started in initState');
  });

  test('searches compare text folded, so accents and case never matter', () {
    final own = RegExp(r'toLowerCase\(\)\)?\.contains\b');
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        // Filter rules match letters as the user wrote them.
        if (f.path != 'lib/core/blacklist.dart')
          for (final (i, line) in f.readAsLinesSync().indexed)
            if (own.hasMatch(line)) '${f.path}:${i + 1}: ${line.trim()}',
    ];
    expect(found, isEmpty, reason: 'fold (lib/core/fold.dart) on both sides');
  });

  test('hidden web pages are opened only with a limit on every call', () {
    final open = RegExp(r'\.hidden\(');
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        for (final (i, line) in f.readAsLinesSync().indexed)
          if (open.hasMatch(line) && !line.contains('_Answering(pages.hidden(') && !line.trimLeft().startsWith('//')) '${f.path}:${i + 1}: $line',
    ];
    expect(found, isEmpty, reason: 'BrowserChecks._hidden: a page that stops answering must not hold up the call waiting on it');
  });

  test('limits on waits outside Hon count only time the app could run', () {
    final wall = RegExp(r'\.timeout\(|\bTimer\.periodic\(stall');
    // Waits on Hon's own isolates, not on anything outside.
    const own = {'packages/extension_engine/lib/src/shared_transport.dart'};
    final found = [
      for (final dir in ['lib', 'packages/extension_engine/lib'])
        for (final f in Directory(dir).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart') && !own.contains(f.path)))
          for (final (i, line) in f.readAsLinesSync().indexed)
            if (wall.hasMatch(line) && !line.trimLeft().startsWith('//')) '${f.path}:${i + 1}: $line',
    ];
    expect(found, isEmpty, reason: 'Awake (packages/extension_engine/lib/src/awake.dart): the wall clock runs on while Android keeps the app frozen');
  });

  test("extensions' engines start in one way, and on Android in a memory of their own", () {
    final starts = RegExp(r'\b(JsEngine|JsWorker\.spawn|JsHere|serveExtensions)\(|\bspawn\(serveExtensions\b');
    const own = {
      'packages/extension_engine/lib/src/extension.dart',
      'packages/extension_engine/lib/src/home.dart',
      'lib/platform/extension_home.dart',
    };
    final found = [
      for (final dir in ['lib', 'packages/extension_engine/lib', 'packages/extension_engine/bin'])
        for (final f in Directory(dir).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart') && !own.contains(f.path)))
          for (final (i, line) in f.readAsLinesSync().indexed)
            if (starts.hasMatch(line) && !line.trimLeft().startsWith('//')) '${f.path}:${i + 1}: $line',
    ];
    expect(found, isEmpty, reason: 'Extension starts its engine where its home says (packages/extension_engine/lib/src/home.dart)');
    expect(File('lib/extensions/extensions.dart').readAsStringSync(), contains('home: _engineHome,'));
    expect(File('lib/main.dart').readAsStringSync(), contains('extensionHome: openExtensionHome,'));
  });

  test('what Hon asks Android as it starts is answered without a window too, as in a scheduled check', () {
    final dart = File('lib/platform/channels.dart').readAsStringSync();
    final engine = File('android/app/src/main/kotlin/io/reader/hon/HonEngine.kt').readAsStringSync();
    final asked = {
      for (final m in RegExp(r"_channel\.invokeMethod(?:<[^(]*>)?\('(\w+)'").allMatches(dart)) m[1]!,
    };
    expect(asked, containsAll(['schedule', 'ready', 'deviceName']));
    expect([for (final name in asked) if (!engine.contains('"$name" ->')) name], isEmpty);
    // Android's question about notices opens over the window.
    expect([for (final m in RegExp(r"MethodChannel\('hon/window'\)\.invokeMethod(?:<[^(]*>)?\('(\w+)'").allMatches(dart)) m[1]], ['allowNotices']);
  });

  test('an isolate that uses timers and lives on always has one waiting', () {
    // These use none.
    const none = {'lib/core/db.dart', 'lib/core/versions.dart', 'lib/core/folder_walk.dart', 'lib/core/local_works.dart', 'lib/extensions/answer_reader.dart'};
    final found = [
      for (final dir in ['lib', 'packages/qjs/lib', 'packages/extension_engine/lib'])
        for (final f in Directory(dir).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart') && !none.contains(f.path)))
          if (f.readAsStringSync() case final text when text.contains('Isolate.spawn(') && !text.contains('spawn(serveExtensions') && !text.contains('keepTimerWaiting();')) f.path,
    ];
    expect(found, isEmpty, reason: 'keepTimerWaiting (packages/qjs/lib/src/timers.dart), or another isolate\'s timers can fire late');
    expect(File('lib/main.dart').readAsStringSync(), contains('keepTimerWaiting();'));
  });

  test("the library's folder is written to only through LibraryWrites", () {
    final place = RegExp(r'library\.root\(\)'), makes = RegExp(r'\.(create|rename|copy|delete|writeAs\w+|openWrite)(Sync)?\(');
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        if (f.readAsStringSync() case final text when place.hasMatch(text) && makes.hasMatch(text) && !text.contains('writes.title(')) f.path,
    ];
    expect(found, isEmpty, reason: 'lib/core/library_writes.dart: writes there take turns with each other and with a change of the folder');
  });

  test('files are read and written only in ways that hold up no other isolate', () {
    final blocking = RegExp(r'\.(readIntoSync|readAs(Bytes|String|Lines)Sync|writeFromSync|writeStringSync|writeAs(Bytes|String)Sync)\(|\b(InputFileStream|OutputFileStream|FileHandle)\(|\bZipFileEncoder\(\)\.\.create\(');
    expect([
      for (final root in ['lib', for (final d in Directory('packages').listSync().whereType<Directory>()) '${d.path}/lib'])
        if (Directory(root).existsSync())
          for (final f in Directory(root).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
            for (final (i, line) in f.readAsLinesSync().indexed)
              if (!line.trimLeft().startsWith('//') && blocking.hasMatch(line))
                '${f.path}:${i + 1}: while it waits for a slow disk the whole app freezes, from an isolate too. Use lib/core/disk.dart, or an async call',
    ], isEmpty);
  });

  test('SQLite files are opened only by Db and the library index', () {
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && f.readAsStringSync().contains('sqlite3.open')) f.path.replaceAll(r'\', '/'),
    ];
    expect(found.toSet(), {'lib/core/db.dart', 'lib/core/library_index.dart'},
        reason: 'what the user made goes through Db, which keeps it when a write fails; the index can be made again');
  });

  test('stores say what changed through the change layer, not counters of their own', () {
    final own = RegExp(r'\b(mixin|with) (Generation|PartVersions)\b');
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        for (final (i, line) in f.readAsLinesSync().indexed)
          if (own.hasMatch(line)) '${f.path}:${i + 1}: $line',
    ];
    expect(found, isEmpty, reason: 'lib/core/change.dart: Store, Part, Derived');
  });

  test('history and unread counts stay in hon.db, not in caches in memory', () {
    final old = RegExp(r'\bhistory\.(entries|finishedIn|finishedKey)\b|\bunreadIn\(|\bclass _Reading\b|\bMap<String, Progress> entries\b');
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        if (!f.path.endsWith('shelf.dart'))
          for (final (i, line) in f.readAsLinesSync().indexed)
            if (old.hasMatch(line) && !line.trimLeft().startsWith('//')) '${f.path}:${i + 1}: $line',
    ];
    expect(found, isEmpty, reason: 'History.of/loadSeries for a series\' readings, Summaries for unread counts');
  });

  test("files are picked through pickFile and pickWorks, which read a file to its end", () {
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        if (!f.path.endsWith('pick_files.dart'))
          for (final (i, line) in f.readAsLinesSync().indexed)
            if (RegExp(r'\bopenFiles?\(').hasMatch(line)) '${f.path}:${i + 1}: $line',
    ];
    expect(found, isEmpty, reason: 'lib/platform/pick_files.dart');
  });

  test("pictures' pixels are read from decoded pictures, not from ones drawn for it", () {
    final drawn = RegExp(r'\.toImage(Sync)?\(');
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        // Covers to be shown, which the engine waits for; it doesn't for ones to be read.
        if (!f.path.endsWith('plain_picture.dart')) for (final (i, line) in f.readAsLinesSync().indexed)
          if (drawn.hasMatch(line)) '${f.path}:${i + 1}: $line',
    ];
    expect(found, isEmpty, reason: "a drawn one can come back with an earlier picture's pixels: coverPixels in lib/ui/widgets.dart");
  });

  test('files of the library are deleted through App.deleteFiles, which can be undone', () {
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart') && !f.path.endsWith('core/deletions.dart')))
        if (RegExp(r'\blibrary\.delete\(').hasMatch(f.readAsStringSync())) f.path,
      for (final f in Directory('lib/ui').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart') && !f.path.endsWith('gallery_card.dart')))
        if (f.readAsStringSync().contains('.deleteFiles(')) f.path,
    ];
    expect(found, isEmpty, reason: 'deleteNow in lib/ui/gallery_card.dart deletes and offers Undo');
  });

  test('where the user is and what screens ask of each other lives in Navigation, not in globals', () {
    final global = RegExp(r'^(final|var|late final) \w+ = (\w+Notifier|\w+State)\b');
    final found = [
      for (final f in Directory('lib/ui').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
        if (!f.path.endsWith('navigation.dart'))
          for (final (i, line) in f.readAsLinesSync().indexed)
            if (global.hasMatch(line)) '${f.path}:${i + 1}: $line',
    ];
    expect(found, isEmpty, reason: 'lib/ui/navigation.dart: Navigation');
  });
}
