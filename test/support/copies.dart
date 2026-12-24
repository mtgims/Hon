import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/best_versions.dart';
import 'package:material_ui/material_ui.dart';

/// A copy on screen, as a Best versions card, a line of an opened one or a row of the other
/// screens: the one from [source] (its name) whose texts have [says] in them.
Finder copyOf(String source, [String says = '']) => find.byElementPredicate((e) {
      if (e.widget is! BestCard && e.widget is! CopyLine && e.widget is! CopyRow) return false;
      final texts = copyTexts(e);
      return texts.any((t) => t == source || t.startsWith('$source · ')) && texts.any((t) => t.contains(says));
    }, description: 'a copy from $source that says "$says"');

/// The texts of the copy [e] draws, without those of the copies listed in it.
List<String> copyTexts(Element e) {
  final out = <String>[];
  void visit(Element c) {
    if (c.widget is CopyLine || c.widget is Icon) return;
    if (c.widget case final RichText r) out.add(r.text.toPlainText());
    c.visitChildElements(visit);
  }

  e.visitChildElements(visit);
  return out;
}
