/// Reflows hard-wrapped license text. Continuation lines are often indented
/// differently from the first one (Apache sections, BSD bullets), so a change
/// of indent can't start a paragraph; Flutter's page assumes it does and cuts
/// sentences in half. A paragraph starts after a blank line, a short line, or
/// at a list item.
class LicensePart {
  final String text;
  final int indent; // 0..3
  final bool centered; // a title, such as "Apache License"
  final bool opens; // first of a block: a blank line came before it
  const LicensePart(this.text, {this.indent = 0, this.centered = false, this.opens = true});
  @override
  String toString() => '${opens ? '' : '+'}${'  ' * indent}${centered ? '^' : ''}$text';
}

final _item = RegExp(r'^([*\-•+]|\(?[0-9]{1,3}[.)]|\(?[a-zA-Z][.)]|\([ivxIVX]{1,4}\))\s');

List<LicensePart> licenseParagraphs(String text) {
  final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').replaceAll('\f', '\n').split('\n');
  int lead(String l) => l.length - l.trimLeft().length;
  final content = lines.where((l) => l.trim().isNotEmpty);
  if (content.isEmpty) return const [];
  final base = content.map(lead).reduce((a, b) => a < b ? a : b);

  final out = <LicensePart>[];
  var block = <String>[];
  void flush() {
    if (block.isEmpty) return;
    final widest = block.map((l) => l.trim().length).reduce((a, b) => a > b ? a : b);
    // Longer lines were never hard-wrapped; a block of short lines is a list
    // of names or an address, one per line.
    final wrapped = widest > 50 && widest <= 100;
    String? cur;
    var curLead = 0, curMin = 0, curLines = 0, prevLen = 0, first = true;
    void end() {
      if (cur == null) return;
      final centered = curLead - base >= 10 && cur!.length < 60;
      // Use the least indented line: the GPL indents only first lines, BSD
      // bullets indent the continuation too.
      final extra = curLines == 1 && curMin - base < 4 ? 0 : curMin - base;
      out.add(LicensePart(cur!, indent: centered ? 0 : (extra / 4).ceil().clamp(0, 3), centered: centered, opens: first));
      cur = null;
      first = false;
    }

    for (final l in block) {
      final t = l.trim();
      final startsNew = cur == null || !wrapped || _item.hasMatch(t) || prevLen < widest * .6 || lead(l) - base >= 10;
      if (startsNew) {
        end();
        cur = t;
        curLead = curMin = lead(l);
        curLines = 1;
      } else {
        cur = '$cur $t';
        if (lead(l) < curMin) curMin = lead(l);
        curLines++;
      }
      prevLen = t.length;
    }
    end();
    block = [];
  }

  for (final l in lines) {
    if (l.trim().isEmpty) {
      flush();
    } else {
      block.add(l);
    }
  }
  flush();
  return out;
}
