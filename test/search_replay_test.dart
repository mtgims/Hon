import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/best_versions.dart';
import 'package:hon/ui/browse.dart';
import 'package:material_ui/material_ui.dart';

import 'browse_test.dart' show FeedSource;
import 'favorites_test.dart' show start;
import 'support/copies.dart';

// A real all-sources search, recorded on a phone, replayed into Best versions: its rows after each
// answer and at the end must stay what they were when the expected file was written. The recording
// holds sites' pages, so it is kept on this PC only (build/search-record/), and the test skips
// without it. REPLAY_WRITE=1 writes the expected file from the code as it is.
const _dir = 'build/search-record';
const _name = 'extras-academy';

/// Answers what the recording says this source answered.
class _Replayed extends FeedSource {
  _Replayed(super.id, super.name, this.rec, {required super.langs});
  final _Recording rec;
  final gate = Completer<void>();

  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    if (q.text == rec.query) {
      await gate.future;
      final a = rec.answers[id]!;
      if (a.error != null) throw SourceException(a.error!, source: id);
      return ResultPage(a.items);
    }
    final n = rec.names['$id\n${q.text}'];
    if (n?.error case final e?) throw SourceException(e, source: id);
    return ResultPage(n?.items ?? const []);
  }

  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    if (!rec.series.containsKey(g.key)) return g;
    return rec.series[g.key] ?? (throw SourceException('not recorded', source: id));
  }
}

class _Recording {
  String query = '';
  final sources = <({String id, String name, List<String> languages})>[];
  final order = <String>[];
  final answers = <String, ({List<Gallery> items, String? error})>{};
  final names = <String, ({List<Gallery> items, String? error})>{};
  final series = <String, Gallery?>{};

  _Recording(File f) {
    List<Gallery> items(Map e) => [for (final j in (e['items'] as List? ?? [])) Gallery.fromJson((j as Map).cast<String, dynamic>())];
    for (final l in f.readAsLinesSync()) {
      final e = jsonDecode(l) as Map;
      switch (e['kind']) {
        case 'start':
          query = e['query'] as String;
          for (final s in e['sources'] as List) {
            sources.add((id: s['id'] as String, name: s['name'] as String, languages: (s['languages'] as List).cast<String>()));
          }
        case 'answer':
          order.add(e['source'] as String);
          answers[e['source'] as String] = (items: items(e), error: e['error'] as String?);
        case 'name':
          names['${e['source']}\n${e['text']}'] = (items: items(e), error: e['error'] as String?);
        case 'series':
          final p = e['page'];
          series[e['key'] as String] = p == null ? null : Gallery.fromJson((p as Map).cast<String, dynamic>());
      }
    }
  }
}

/// Each Best versions copy on screen: its key and the text it shows, without times that move with
/// the day the test runs.
List<String> _rows(WidgetTester t) => [
      for (final e in find.byWidgetPredicate((w) => w is BestCard || w is CopyLine, skipOffstage: false).evaluate())
        [
          switch (e.widget) { BestCard(:final row) => row.head.key, CopyLine(:final copy) => copy.gallery.key, _ => '' },
          for (final s in copyTexts(e)) s.replaceAll(RegExp(r'( · )?(\d+ (min|h|days|weeks|months|years) ago|yesterday|just now)'), ''),
        ].join(' | '),
    ];

void main() {
  final file = File('$_dir/$_name.jsonl');
  testWidgets('a recorded all-sources search gives the same Best versions rows', (t) async {
    final rec = _Recording(file);
    await start(t, layout: 'touch', size: const Size(800, 6000), style: 'material');
    app.settings.set('versions.quality', false);
    app.sources.clear();
    final replayed = <String, _Replayed>{};
    for (final s in rec.sources) {
      if (!rec.answers.containsKey(s.id)) continue;
      app.sources[s.id] = replayed[s.id] = _Replayed(s.id, s.name, rec, langs: s.languages);
    }
    await t.pumpWidget(MaterialApp(home: Scaffold(body: AllSourcesResults(SearchQuery(text: rec.query)))));
    await t.pump();
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 150));
      }
    }

    final seen = <String, Object>{};
    for (final (i, id) in rec.order.indexed) {
      replayed[id]!.gate.complete();
      await settle();
      seen['after answer ${i + 1} ($id)'] = _rows(t);
    }
    // Opened, then "All".
    for (var i = 0; i < 2; i++) {
      for (final e in find.descendant(of: find.byType(BestCard, skipOffstage: false), matching: find.byIcon(Icons.expand_more, skipOffstage: false), skipOffstage: false).evaluate().toList()) {
        e.findAncestorWidgetOfExactType<InkWell>()!.onTap!();
      }
      await settle();
    }
    await settle();
    seen['at the end, expanded'] = _rows(t);
    expect((seen['at the end, expanded']! as List).length, greaterThan(3), reason: 'the recording finds copies on several sources');

    final expected = File('$_dir/$_name.expected.json');
    final json = const JsonEncoder.withIndent('  ').convert(seen);
    if (Platform.environment['REPLAY_WRITE'] == '1') {
      expected.writeAsStringSync(json);
    } else {
      final was = (jsonDecode(expected.readAsStringSync()) as Map).cast<String, Object?>();
      for (final k in was.keys) {
        expect(seen[k], was[k], reason: k);
      }
      expect(seen.keys, was.keys);
    }
    await t.pumpWidget(const SizedBox());
  }, skip: !file.existsSync());
}
