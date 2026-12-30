import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/found_chapters.dart';
import 'package:hon/core/l10n.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/shelf.dart';

void main() {
  final a = Gallery(source: 's', id: 'a', title: 'A', kind: 'series'), b = Gallery(source: 's', id: 'b', title: 'B', kind: 'series');
  Chapter c(double? n, [String? id]) => Chapter(id: id ?? '$n', title: '', number: n);
  final evening = DateTime(2026, 3, 5, 20), morning = DateTime(2026, 3, 5, 8), before = DateTime(2026, 3, 4, 23, 59);
  (ShelfUpdate, Gallery) found(Gallery g, double? n, DateTime at, [String? id]) => (ShelfUpdate(g.seriesKey, c(n, id), at), g);
  List<String> shape(List<FoundChapters> l) => [for (final f in l) '${f.series.title}: ${[for (final u in f.found) u.chapter.number!.toInt()].join(' ')}'];

  test('chapters of a series found the same day share a row, where the newest is, the first to read first', () {
    final l = bySeries([
      found(a, 12, evening),
      found(b, 3, evening),
      found(a, 11, morning),
      found(a, 10, morning),
      found(a, 9, before),
      found(b, 2, before),
      found(b, 1, before),
    ]);
    expect(shape(l), [
      'A: 10 11 12',
      'B: 3',
      'A: 9',
      'B: 1 2',
    ]);
    expect(l.first.at, evening);
    expect([for (final f in l) f.key], ['s:a@2026-3-5', 's:b#3.0', 's:a#9.0', 's:b@2026-3-4']);
    expect([for (final f in l.first.each) f.key], ['s:a#10.0', 's:a#11.0', 's:a#12.0']);
  });

  test('one that came late takes its place by number; without numbers they stay as they came', () {
    expect(shape(bySeries([found(a, 90, evening), found(a, 92, morning), found(a, 91, morning)])), ['A: 90 91 92']);
    final l = bySeries([found(a, null, evening, 'z'), found(a, 7, morning, 'y'), found(a, null, morning, 'x')]);
    expect([for (final u in l.single.found) u.chapter.id], ['x', 'y', 'z']);
  });

  test('a row says which chapters it holds', () {
    String label(List<double?> n) => chaptersLabel([for (final x in n) c(x)]);
    expect(label([91, 92, 93]), 'Chapters 91–93');
    expect(label([4, 5]), 'Chapters 4–5');
    expect(label([3, 7, 8, 9]), 'Chapters 3 and 7–9');
    expect(label([10, 10.5, 11]), 'Chapters 10, 10.5 and 11');
    expect(label([5, 5]), 'Chapter 5', reason: 'two uploads of one chapter');
    expect(label([1, 3, 5, 7, 9, 11]), 'Chapters 1, 3, 5, 7 and 2 more');
    expect(label([1, null, 3]), '3 chapters');
    setLanguage('es-419');
    addTearDown(() => setLanguage('en'));
    expect(label([91, 92, 93]), 'Capítulos 91–93');
  });
}
