import 'l10n.dart';
import 'models.dart';
import 'shelf.dart';

/// New chapters of one series that share a row in Updates.
class FoundChapters {
  FoundChapters(this.series, this.found) : assert(found.isNotEmpty);
  final Gallery series;

  /// The first to read first.
  final List<ShelfUpdate> found;

  bool get single => found.length == 1;

  /// When the last of them was found.
  late final DateTime at = found.map((u) => u.at).reduce((a, b) => a.isAfter(b) ? a : b);

  String get key => single ? '${found.single.key}#${found.single.chapter.id}' : '${found.first.key}@${at.year}-${at.month}-${at.day}';

  String get label => single ? found.single.chapter.label : chaptersLabel([for (final u in found) u.chapter]);

  /// Each on its own.
  late final List<FoundChapters> each = [for (final u in found) FoundChapters(series, [u])];
}

/// [found], newest first, with those of one series found on the same day together, where the
/// newest of them is.
List<FoundChapters> bySeries(Iterable<(ShelfUpdate, Gallery)> found) {
  final groups = <(String, int, int, int), (Gallery, List<ShelfUpdate>)>{};
  for (final (u, series) in found) {
    (groups[(u.key, u.at.year, u.at.month, u.at.day)] ??= (series, [])).$2.add(u);
  }
  return [for (final (series, list) in groups.values) FoundChapters(series, _inOrder(list))];
}

/// [found], newest first, in the order to read: by number, and as they came where one has none.
List<ShelfUpdate> _inOrder(List<ShelfUpdate> found) {
  final came = found.reversed.toList();
  if (came.any((u) => u.chapter.number == null)) return came;
  final at = [for (final (i, u) in came.indexed) (u.chapter.number!, i)]
    ..sort((a, b) => a.$1 == b.$1 ? a.$2.compareTo(b.$2) : a.$1.compareTo(b.$1));
  return [for (final (_, i) in at) came[i]];
}

/// "Chapters 91–100", "Chapters 3, 7–9 and 10.5", or how many when one has no number.
String chaptersLabel(List<Chapter> chapters, {int shown = 4}) {
  final numbers = {for (final c in chapters) c.number}.nonNulls.toList()..sort();
  if (chapters.any((c) => c.number == null)) return plural(chapters.length, '1 chapter', '{n} chapters');
  String name(double n) => n == n.truncateToDouble() ? '${n.toInt()}' : '$n';
  final runs = <String>[];
  for (var i = 0; i < numbers.length; i++) {
    final from = numbers[i];
    while (from == from.truncateToDouble() && i + 1 < numbers.length && numbers[i + 1] == numbers[i] + 1) {
      i++;
    }
    runs.add(numbers[i] == from ? name(from) : '${name(from)}–${name(numbers[i])}');
  }
  if (numbers.length == 1) return tr('Chapter {n}', {'n': runs.single});
  return tr('Chapters {list}', {
    'list': runs.length > shown ? tr('{list} and {n} more', {'list': runs.take(shown).join(', '), 'n': runs.length - shown}) : listed(runs),
  });
}
