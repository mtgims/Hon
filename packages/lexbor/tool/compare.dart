// Compares what Hon's selects answer with lexbor against the Dart html package Hon used before
// (0.15.7), over a folder of saved pages and a file of selectors (one a line):
//   dart run tool/compare.dart <pages> <selectors> [report.json]
// Pages are UTF-8 HTML files. Run it when updating lexbor; differences are counted by kind and
// selector, with a few page names for each.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as hp;
import 'package:lexbor/lexbor.dart';

Future<Map<String, Object?>> _run(List<String> files, List<String> sels) async {
  final counts = <String, int>{}, bySel = <String, Map<String, int>>{}, examples = <String, List<String>>{};
  void note(String kind, String sel, String page) {
    counts[kind] = (counts[kind] ?? 0) + 1;
    (bySel[sel] ??= {})[kind] = (bySel[sel]![kind] ?? 0) + 1;
    final l = examples['$kind\t$sel'] ??= [];
    if (l.length < 3) l.add(page);
  }

  final selectors = HtmlSelectors();
  for (final f in files) {
    final bytes = File(f).readAsBytesSync();
    final page = f.split(Platform.pathSeparator).last;
    final d = hp.parse(utf8.decode(bytes, allowMalformed: true));
    final lx = HtmlDoc.parse(bytes);
    for (final sel in sels) {
      List<dom.Element>? a;
      List? b;
      try {
        a = d.querySelectorAll(sel);
      } catch (_) {}
      try {
        final j = selectors.select(lx, sel, max: 1 << 30);
        b = jsonDecode(j.text) as List;
        j.dispose();
      } on BadSelector {
        b = null;
      }
      counts['checks'] = (counts['checks'] ?? 0) + 1;
      if (a == null && b == null) continue;
      if (a == null) {
        note('only lexbor accepts', sel, page);
        continue;
      }
      if (b == null) {
        note('only dart accepts', sel, page);
        continue;
      }
      counts['matches'] = (counts['matches'] ?? 0) + a.length;
      if (a.length != b.length) {
        note('match count', sel, page);
        continue;
      }
      for (var i = 0; i < a.length; i++) {
        final y = b[i] as Map;
        if (a[i].text.trim() != y['text']) note('text', sel, page);
        final attrs = a[i].attributes, other = y['attrs'] as Map;
        if (attrs.length != other.length || attrs.entries.any((e) => other['${e.key}'] != e.value)) note('attrs', sel, page);
        if (a[i].outerHtml != y['html']) note('html', sel, page);
      }
    }
    lx.dispose();
  }
  selectors.dispose();
  return {'counts': counts, 'bySel': bySel, 'examples': examples};
}

Future<void> main(List<String> args) async {
  final files = Directory(args[0]).listSync().whereType<File>().map((f) => f.path).toList()..sort();
  final sels = File(args[1]).readAsLinesSync().where((s) => s.isNotEmpty).toList();
  final n = Platform.numberOfProcessors;
  final parts = await Future.wait([
    for (var i = 0; i < n; i++) Isolate.run(() => _run([for (var j = i; j < files.length; j += n) files[j]], sels)),
  ]);
  final counts = <String, int>{}, bySel = <String, Map<String, int>>{}, examples = <String, List<String>>{};
  for (final p in parts) {
    (p['counts'] as Map<String, int>).forEach((k, v) => counts[k] = (counts[k] ?? 0) + v);
    (p['bySel'] as Map<String, Map<String, int>>)
        .forEach((s, m) => m.forEach((k, v) => (bySel[s] ??= {})[k] = (bySel[s]![k] ?? 0) + v));
    (p['examples'] as Map<String, List<String>>).forEach((k, v) => (examples[k] ??= []).addAll(v));
  }
  stdout.writeln(counts);
  for (final kind in ['match count', 'text', 'attrs']) {
    final l = bySel.entries.where((e) => e.value[kind] != null).toList()..sort((a, b) => b.value[kind]! - a.value[kind]!);
    if (l.isNotEmpty) stdout.writeln('$kind: ${[for (final e in l.take(8)) '${e.key} (${e.value[kind]})'].join(', ')}');
  }
  if (args.length > 2) {
    File(args[2]).writeAsStringSync(const JsonEncoder.withIndent(' ').convert({'counts': counts, 'bySel': bySel, 'examples': examples}));
  }
}
