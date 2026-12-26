import 'image_size.dart' show PageSize;
import '../sources/source.dart' show SourceException;
import 'net.dart' show NetException;

/// What a copy's sample pages showed: how wide its pages are ([pageWidth], 0 when unknown),
/// whether none of them loaded, and whether one was slow to answer.
typedef PageProbe = ({int px, bool broken, bool slow});

/// Pages to try as samples, in order: one from the middle (first pages are often covers or
/// credits), then one from each half.
List<int> samplePages(int pages) => pages == 0 ? [1, 0] : {pages ~/ 2, pages ~/ 4, pages * 3 ~/ 4}.toList();

/// How wide a copy's pages are, from some of their sizes: the middle one of the upright
/// pages' widths. The width is what a reader sees of a page's detail: a long strip's pieces may
/// be cut anywhere, some of them wider than tall. When every page is wider than tall they are
/// two pages side by side, and count half, unless they're too wide even for that: a strip's.
int pageWidth(List<PageSize> sizes) {
  if (sizes.isEmpty) return 0;
  final upright = [for (final s in sizes) if (s.height >= s.width) s.width];
  final widths = (upright.isNotEmpty ? upright : [for (final s in sizes) s.width < s.height * 2 ? s.width ~/ 2 : s.width])..sort();
  return widths[(widths.length - 1) ~/ 2];
}

/// One copy's sample pages, asked for only as far as they're needed: [first] until one says how
/// wide the pages are, [all] the rest, each page once.
class PageCheck {
  PageCheck(this.samples, this._size);

  /// How many pages there are to ask for.
  final int samples;

  /// The size of sample page [sample], from 0; null when what came isn't a picture it can read.
  /// [attempt] counts the pages that failed before it. Throws when the page doesn't load.
  final Future<PageSize?> Function(int sample, int attempt) _size;

  final _sizes = <PageSize>[];
  var _asked = 0, _failed = 0, _refused = false, _slow = false;
  Future<void> _last = Future.value();

  static const _slowAfter = Duration(seconds: 6);

  PageProbe get found => (px: pageWidth(_sizes), broken: _asked > 0 && _failed == _asked && !_refused, slow: _slow);

  /// Until an upright page: one wider than tall may be two pages or a strip's piece.
  Future<PageProbe> first() => _ask(() => _sizes.any((s) => s.height >= s.width));

  Future<PageProbe> all() => _ask(() => false);

  Future<PageProbe> _ask(bool Function() enough) async {
    // One caller at a time, so no page is asked for twice.
    final turn = _last.then((_) async {
      while (_asked < samples && !enough()) {
        final page = _asked++;
        final took = Stopwatch()..start();
        try {
          if (await _size(page, _failed) case final s?) _sizes.add(s);
          _slow = _slow || took.elapsed > _slowAfter;
        } catch (e) {
          _failed++;
          // Asked too often says nothing about the pages, and asking on makes it worse.
          if (e is NetException && e.status == 429 || e is SourceException && e.code == 'limit') {
            _refused = true;
            break;
          }
        }
      }
    });
    _last = turn;
    await turn;
    return found;
  }
}
