import 'dart:ffi';
import 'dart:convert';

import 'package:hon_html/hon_html.dart';
import 'package:test/test.dart';

void main() {
  late HtmlSelectors sel;
  setUp(() => sel = HtmlSelectors());
  tearDown(() => sel.dispose());

  HtmlDoc page(String html) {
    final d = HtmlDoc.parse(utf8.encode(html));
    addTearDown(d.dispose);
    return d;
  }

  Object? select(HtmlDoc d, String s, [List<HtmlField>? fields, int max = 1 << 20]) {
    final j = sel.select(d, s, fields: fields, max: max);
    try {
      expect(j.data.asTypedList(j.length + 1).last, 0, reason: 'the JSON ends in a 0 byte');
      return jsonDecode(j.text);
    } finally {
      j.dispose();
    }
  }

  test('each match once, in page order, as text, html and attributes', () {
    final d = page('<ul><li class="a x" data-n="1">  one </li><li>t"wo</li></ul>');
    expect(select(d, 'li.x, li'), [
      {'text': 'one', 'html': '<li class="a x" data-n="1">  one </li>', 'attrs': {'class': 'a x', 'data-n': '1'}},
      {'text': 't"wo', 'html': '<li>t"wo</li>', 'attrs': {}},
    ]);
  });

  test('fields read the first match, every match, an attribute or the element itself', () {
    final d = page('<div class="item" data-id="7"><a href="/a"> A </a><a href="/b">B</a><span>s</span></div>'
        '<div class="item"></div>');
    expect(select(d, '.item', const [
      HtmlField('id', '', attr: 'data-id'),
      HtmlField('self', ''),
      HtmlField('first', 'a'),
      HtmlField('href', 'a', attr: 'href'),
      HtmlField('all', 'a', attr: 'href', all: true),
      HtmlField('texts', 'a', all: true),
      HtmlField('none', 'b'),
      HtmlField('noAttr', 'span', attr: 'title'),
    ]), [
      {'id': '7', 'self': 'A Bs', 'first': 'A', 'href': '/a', 'all': ['/a', '/b'], 'texts': ['A', 'B'], 'none': null, 'noAttr': null},
      {'id': null, 'self': '', 'first': null, 'href': null, 'all': [], 'texts': [], 'none': null, 'noAttr': null},
    ]);
    expect(select(d, 'span', const []), [{}]);
  });

  test('text is trimmed exactly as Dart trims', () {
    const codes = [
      9, 10, 11, 12, 13, 32, 0x85, 0xA0, 0x1680, 0x2000, 0x2005, 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF, //
      0x200B, 0x180E, 0x1F600, 0x41,
    ];
    for (final c in codes) {
      final s = String.fromCharCode(c);
      final text = '$s${s}x y$s';
      final d = page('<p>${const HtmlEscape().convert(text)}</p>');
      // The parser turns \r into \n and \f stays, as the Dart parser did.
      expect((select(d, 'p')! as List).single['text'], text.replaceAll('\r', '\n').trim(), reason: 'U+${c.toRadixString(16)}');
    }
  });

  test('a bad selector names itself, whether the selector or a field', () {
    final d = page('<p>x</p>');
    expect(() => sel.select(d, 'p[[', max: 1000), throwsA(isA<BadSelector>().having((e) => e.selector, 'selector', 'p[[')));
    expect(() => sel.select(d, '', max: 1000), throwsA(isA<BadSelector>()));
    expect(
        () => sel.select(d, 'p', fields: const [HtmlField('ok', 'b'), HtmlField('bad', 'a >> b')], max: 1000),
        throwsA(isA<BadSelector>().having((e) => e.selector, 'selector', 'a >> b')));
    expect(select(d, 'b', const [HtmlField('bad', 'a >> b')]), isEmpty, reason: 'fields are read only for matches');
    expect(select(d, 'p'), hasLength(1), reason: 'still usable');
  });

  test('template contents are children, and noscript holds text', () {
    final d = page('<div><template><h3>in</h3><template><b>deep</b></template></template></div>'
        '<noscript><img src="x.jpg"></noscript>');
    expect([for (final m in select(d, 'h3, b')! as List) m['text']], ['in', 'deep']);
    expect(select(d, 'img'), isEmpty);
    expect((select(d, 'noscript')! as List).single['text'], '<img src="x.jpg">');
  });

  test('bytes that are not UTF-8 come out as U+FFFD, and NUL bytes do no harm', () {
    final bytes = [...utf8.encode('<p title="a'), 0xFF, ...utf8.encode('b">x'), 0xC3, 0x28, 0, ...utf8.encode('y</p>')];
    final d = HtmlDoc.parse(bytes);
    addTearDown(d.dispose);
    final m = (select(d, 'p')! as List).single as Map;
    expect(m['attrs']['title'], 'a�b');
    expect(m['text'], startsWith('x�('));
    expect(m['text'], endsWith('y'));
  });

  test('an answer past the size it was given is refused', () {
    final d = page('<ul>${'<li>item</li>' * 1000}</ul>');
    expect(() => sel.select(d, 'li', max: 1000), throwsA(isA<SelectTooBig>()));
    expect(select(d, 'li', null, 1 << 20), hasLength(1000));
  });

  test('more selectors than are kept still answer right, before and after', () {
    final d = page('<div>${[for (var i = 0; i < 300; i++) '<p class="c$i">$i</p>'].join()}</div>');
    for (var round = 0; round < 2; round++) {
      for (var i = 0; i < 300; i += 7) {
        expect([for (final m in select(d, '.c$i')! as List) m['text']], ['$i']);
      }
    }
    final fields = [for (var i = 0; i < 60; i++) HtmlField('f$i', '.c$i')];
    for (var round = 0; round < 6; round++) {
      final m = (select(d, 'div', fields)! as List).single as Map;
      expect(m['f0'], '0');
      expect(m['f59'], '59');
    }
  });

  test('nesting far deeper than any real page parses', () {
    final d = page('${'<div>' * 5000}x');
    expect((select(d, 'div:not(:has(div))')! as List).single['text'], 'x');
  });

  test('a select with many options parses, and [selected] finds the chosen one', () {
    final d = page('<select>${'<option>c' * 64000}<option selected>last</select>');
    expect(select(d, 'option', const [HtmlField('t', '')])! as List, hasLength(64001));
    expect((select(d, 'option[selected]')! as List).single['text'], 'last');
  });

  test('a page that would build far more nodes than its size allows is given up on', () {
    String reopened(int n) =>
        '<body>${[for (var i = 0; i < n; i++) '<b $i>'].join()}${[for (var i = 0; i < n; i++) '<i $i>'].join()}${'x</b>' * n}';
    expect(() => HtmlDoc.parse(utf8.encode(reopened(2000))), throwsA(isA<PageTooComplex>()));
    expect(() => HtmlDoc.parse(utf8.encode('<body>${'<br>' * 1100000}')), throwsA(isA<PageTooComplex>()));
    expect(() => HtmlDoc.parse(utf8.encode('<body>${'<br>' * 200000}')), returnsNormally);
  });

  test('a page that would take minutes to parse is given up on near its time budget', () {
    // Timed here: a test's timeout can't interrupt a native call. Parsed to the end, this takes
    // over a minute; the budget for its 346 KB is 1.35 s.
    final html = '<body>${[for (var i = 0; i < 16000; i++) '<b $i>'].join()}'
        '${[for (var i = 0; i < 16000; i++) '<i $i>'].join()}${'x</b>' * 16000}';
    final sw = Stopwatch()..start();
    expect(() => HtmlDoc.parse(utf8.encode(html)), throwsA(isA<PageTooComplex>()));
    expect(sw.elapsed, lessThan(const Duration(seconds: 15)));
  });

  test('a selector too slow for the page is stopped', () {
    // Each p looks through every later sibling: run to the end, over 20 s.
    final d = page('<div>${'<p>' * 60000}</div>');
    final sw = Stopwatch()..start();
    expect(() => sel.select(d, 'p:has(~ q)', max: 1 << 20), throwsA(isA<SelectTooSlow>()));
    expect(sw.elapsed, lessThan(const Duration(seconds: 15)));
    expect(select(d, 'p:not(:has(~ p))'), hasLength(1));
  });

  test('disposing twice is harmless, and using after dispose throws', () {
    final d = HtmlDoc.parse(utf8.encode('<p>'));
    d.dispose();
    d.dispose();
    expect(() => sel.select(d, 'p', max: 100), throwsStateError);
  });
}
