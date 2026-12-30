import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/core/list_edit.dart';
import 'package:hon/core/settings.dart';

void main() {
  String edit(String before, String after, String now) => editedList(before.split(''), after.split(''), now.split('')).join();

  test('with nothing changed meanwhile, a list becomes what the edit made it', () {
    for (final (before, after) in [('abc', 'abxc'), ('abc', 'aXc'), ('abc', 'ca'), ('abc', 'cab'), ('abc', 'xyz'), ('aab', 'aba'), ('', 'ab'), ('abc', ''), ('abcd', 'dXa')]) {
      expect(edit(before, after, before), after, reason: '$before to $after');
    }
  });

  test('what came in meanwhile stays, wherever it is', () {
    expect(edit('abc', 'aXc', 'zabcd'), 'zaXcd', reason: 'an edit');
    expect(edit('abc', 'ac', 'zabcd'), 'zacd', reason: 'a removal');
    expect(edit('abc', 'abcx', 'abcz'), 'abczx', reason: 'one added at the end');
    expect(edit('ac', 'abc', 'azc'), 'abzc', reason: 'one put back in its place');
    expect(edit('abc', 'cab', 'azbc'), 'czab', reason: 'another order');
  });

  test('what was taken away meanwhile stays away, unless it is what was edited', () {
    expect(edit('abc', 'aXc', 'ac'), 'aXc');
    expect(edit('abc', 'abcx', 'ac'), 'acx');
    expect(edit('abc', 'ab', 'ab'), 'ab');
  });

  test('an item keeps being itself when it is moved or edited in place', () {
    expect(sameItems(['a', 'b', 'c'], ['c', 'a', 'b']), [2, 0, 1]);
    expect(sameItems(['a', 'b', 'c'], ['a', 'x', 'c', 'y']), [0, 1, 2, null]);
    expect(sameItems(['a', 'a'], ['a', 'b']), [0, 1]);
    expect(sameItems(['a', 'b', 'c', 'd'], ['x', 'y', 'c', 'd']), [0, 1, 2, 3]);
  });

  test('an Undo takes back what it was for, and leaves a rule that came in since', () {
    final s = Settings();
    s.rules = [BlRule(pattern: 'a'), BlRule(pattern: 'b')];
    final before = s.rules, after = [before.first];
    s.editRules(before, after);
    s.rules = [...s.rules, BlRule(pattern: 'new')];
    s.editRules(after, before);
    expect({for (final r in s.rules) r.pattern}, {'a', 'b', 'new'});
  });

  test('the catalogue’s own tabs are edited like the user’s', () {
    final s = Settings(), tabs = s.catalogueTabs;
    s.editCatalogueTabs(tabs, [...tabs]..[1] = const CatalogueTab('Mine', CatalogueQuery()));
    expect([for (final t in s.catalogueTabs) t.name], ['', 'Mine', '', '', '', '']);
  });
}
