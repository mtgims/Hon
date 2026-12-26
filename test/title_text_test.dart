import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;
import 'support/fonts.dart';

/// The lines [text] is drawn on.
List<String> lines(WidgetTester t, String text) {
  final r = t.renderObject<RenderParagraph>(find.descendant(of: find.text(text), matching: find.byType(RichText)));
  final p = TextPainter(text: r.text, textDirection: r.textDirection, textScaler: r.textScaler, maxLines: r.maxLines)..layout(maxWidth: r.size.width);
  final out = <String>[];
  for (var at = 0; at < text.length;) {
    final b = p.getLineBoundary(TextPosition(offset: at));
    if (b.end <= at) break;
    out.add(text.substring(b.start, b.end).trim());
    at = b.end;
  }
  p.dispose();
  return out;
}

double shrunk(WidgetTester t, String text) => t.getRect(find.text(text)).width / t.renderObject<RenderBox>(find.text(text)).size.width;

void main() {
  const style = TextStyle(fontFamily: 'Roboto', fontSize: 12, fontWeight: FontWeight.w700);
  Future<void> show(WidgetTester t, String title, double width, {double scale = 1}) async {
    await realFonts(t);
    await t.pumpWidget(MaterialApp(home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Align(alignment: Alignment.topLeft, child: SizedBox(width: width, child: TitleText(title, style: style, maxLines: 3))))));
  }

  testWidgets('a word that nearly fits makes the title smaller instead of breaking', (t) async {
    const title = "The Swordmaster's Son";
    await show(t, title, 70);
    expect(lines(t, title), ['The', "Swordmaster's", 'Son']);
    expect(shrunk(t, title), inInclusiveRange(.7, .95));
    expect(t.getRect(find.text(title)).right, lessThanOrEqualTo(70.01));
  });

  testWidgets('the word stays whole at every width and text size', (t) async {
    const title = "The Swordmaster's Youngest Son";
    final broken = <String>[];
    for (final scale in [1.0, 1.15, 1.3, 1.5, 1.8]) {
      for (var width = 60.0; width < 170; width += 3.7) {
        await show(t, title, width, scale: scale);
        if (!lines(t, title).join('|').contains("Swordmaster's")) broken.add('$width at $scale');
      }
    }
    expect(broken, isEmpty);
  });

  testWidgets('a title whose words fit is drawn at its size', (t) async {
    const title = 'The Swordmaster Son';
    await show(t, title, 120);
    expect(shrunk(t, title), 1);
  });

  testWidgets('a word far too long breaks at full size', (t) async {
    const title = 'Donaudampfschifffahrtsgesellschaft';
    await show(t, title, 70);
    expect(shrunk(t, title), 1);
    expect(lines(t, title).length, greaterThan(1));
  });

  testWidgets('with large text it can shrink further, never under what is readable', (t) async {
    const title = "The Swordmaster's Son";
    await show(t, title, 100, scale: 2);
    expect(lines(t, title), contains("Swordmaster's"));
    expect(shrunk(t, title), lessThan(.7));
  });

  testWidgets('a title without spaces, or joined by hyphens, breaks where it may at full size', (t) async {
    for (final title in ['月が導く異世界道中と長い題名', 'Kara-Hajimeru/Isekai-Seikatsu']) {
      await show(t, title, 70);
      expect(shrunk(t, title), 1, reason: title);
      expect(lines(t, title).length, greaterThan(1), reason: title);
    }
    expect(lines(t, 'Kara-Hajimeru/Isekai-Seikatsu').every((l) => RegExp(r'[-/]$').hasMatch(l) || l == 'Seikatsu'), isTrue);
  });

  for (final layout in ['overlay', 'cover']) {
    testWidgets("a card three across a small phone keeps its title's words whole ($layout)", (t) async {
      await realFonts(t);
      await start(t, layout: 'touch', size: const Size(320, 640), style: 'material');
      app.settings
        ..set('grid.layout', layout)
        ..set('theme.font', 'Roboto');
      const title = "The Swordmaster's Son";
      await t.pumpWidget(MaterialApp(
          theme: ThemeData(fontFamily: 'Roboto'),
          home: Center(child: SizedBox(width: 92, height: 180, child: GalleryCard(Gallery(source: 'x', id: '1', title: title))))));
      await t.pump();
      expect(lines(t, title), everyElement(isNot(anyOf('Swordmast', endsWith('Swordmaster'), endsWith("Swordmaster'")))));
      expect(lines(t, title).join('|'), contains("Swordmaster's"));
      await t.pumpWidget(const SizedBox());
    });
  }
}
