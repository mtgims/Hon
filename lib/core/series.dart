import '../sources/source.dart';
import 'models.dart';
import 'shelf.dart';
import 'work.dart';

/// Series pages from their sites: one request for everyone who asks while it's on its way, and
/// the last one seen of each series, so the reader knows what comes next and a page seen a few
/// minutes ago needn't be asked for again.
class SeriesPages {
  SeriesPages(this.shelf);
  final Shelf shelf;

  final _going = <String, _Load>{};
  final _seen = <String, (Gallery, DateTime)>{};

  /// [g]'s page from [src]. [onPart] gets the first part of a long series as soon as it's in;
  /// asked while the same page is on its way (the series page and its Read button), both get
  /// the one answer. The site is told to stop only once every caller's [stop] has stopped (a
  /// caller without one always wants it); a load given up that way is never joined again.
  /// [within]: the page seen last, when it was seen that recently. [keep] false: it isn't kept as
  /// the last one seen, for work that looks at thousands once.
  Future<Gallery> get(Source src, Gallery g, {void Function(Gallery first)? onPart, Stop? stop, Duration? within, bool keep = true}) {
    final key = g.key;
    if (within != null && g.isSeries) {
      if (_seen[g.seriesKey] case (final seen, final at) when DateTime.now().difference(at) <= within) return Future.value(seen);
    }
    var load = _going[key];
    if (load == null || load.stop.stopped) {
      final l = load = _going[key] = _Load();
      l.future = () async {
        try {
          final d = await src.detailInParts(g, (first) {
            for (final f in [...l.parts]) {
              f(first);
            }
          }, stop: l.stop);
          l.keep ? remember(d) : shelf.refresh(d);
          return d;
        } finally {
          if (identical(_going[key], l)) _going.remove(key);
        }
      }();
    }
    final l = load;
    l.keep |= keep;
    if (onPart != null) l.parts.add(onPart);
    l.asking++;
    stop?.onStop(() {
      if (--l.asking == 0) l.stop.stop();
    });
    return l.future;
  }

  /// [g] with the chapters that came out since, unless its page was seen [within] that time.
  Future<Gallery> newest(Source src, Gallery g, {required Duration within, Stop? stop}) async {
    if (_seen[g.seriesKey] case (final seen, final at) when DateTime.now().difference(at) <= within) return seen;
    final now = await src.latest(g, stop: stop);
    remember(now);
    return now;
  }

  /// The last page seen of the series [seriesKey] this run, with its chapters.
  Gallery? known(String seriesKey) => _seen[seriesKey]?.$1;

  /// Keeps [series] as the latest seen, and brings the library's copy up to date.
  void remember(Gallery series) {
    if (series.isSeries && series.chapters.isNotEmpty) _seen[series.seriesKey] = (series, DateTime.now());
    shelf.refresh(series);
  }
}

class _Load {
  late final Future<Gallery> future;
  final stop = Stop();
  final parts = <void Function(Gallery)>[];
  int asking = 0;
  bool keep = false;
}
