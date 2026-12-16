import '../sources/source.dart';
import 'models.dart';
import 'shelf.dart';
import 'work.dart';

/// Series pages from their sites: one request for everyone who asks while it's on its way, and
/// the last one seen of each series, so the reader knows what comes next.
class SeriesPages {
  SeriesPages(this.shelf);
  final Shelf shelf;

  final _loads = Shared<String, Gallery>(keep: Duration.zero);
  final _parts = <String, List<void Function(Gallery)>>{};
  final _seen = <String, Gallery>{};

  /// [g]'s page from [src]. [onPart] gets the first part of a long series as soon as it's in;
  /// asked while the same page is on its way (the series page and its Read button), both get
  /// the one answer.
  Future<Gallery> get(Source src, Gallery g, {void Function(Gallery first)? onPart}) {
    if (onPart != null) (_parts[g.key] ??= []).add(onPart);
    return _loads.get(g.key, () async {
      try {
        final d = await src.detailInParts(g, (first) {
          for (final f in [...?_parts[g.key]]) {
            f(first);
          }
        });
        remember(d);
        return d;
      } finally {
        _parts.remove(g.key);
      }
    });
  }

  /// The last page seen of the series [seriesKey] this run, with its chapters.
  Gallery? known(String seriesKey) => _seen[seriesKey];

  /// Keeps [series] as the latest seen, and brings the library's copy up to date.
  void remember(Gallery series) {
    if (series.isSeries && series.chapters.isNotEmpty) _seen[series.seriesKey] = series;
    shelf.refresh(series);
  }
}
