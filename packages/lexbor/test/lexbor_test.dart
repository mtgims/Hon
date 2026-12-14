import 'dart:convert';

import 'package:lexbor/lexbor.dart';
import 'package:test/test.dart';

void main() {
  test('selects with text, html and attributes', () {
    final p = LexborPage.parse(utf8.encode('<ul><li class="a" data-x="1">one</li><li>t"wo</li></ul>'));
    addTearDown(p.dispose);
    expect(jsonDecode(p.selectJson('li')), [
      {'text': 'one', 'html': '<li class="a" data-x="1">one</li>', 'attrs': {'class': 'a', 'data-x': '1'}},
      {'text': 't"wo', 'html': '<li>t"wo</li>', 'attrs': {}},
    ]);
    expect(() => p.selectJson('li[['), throwsA(isA<BadSelector>()));
  });

  test('template contents are selected like any children', () {
    final p = LexborPage.parse(utf8.encode('<div><template><h3>in</h3><template><b>deep</b></template></template></div>'));
    addTearDown(p.dispose);
    expect([for (final m in jsonDecode(p.selectJson('h3, b'))) m['text']], ['in', 'deep']);
    expect((jsonDecode(p.selectJson('div')) as List).single['text'], 'indeep');
  });
}
