import 'dart:ui' show Size;

import 'package:flutter/foundation.dart' show ChangeNotifier;

import 'local_pages.dart' show LocalPage;
import 'models.dart';
import 'reader_session.dart';
import 'work.dart';

/// A chapter's pages as the reader gets them: from disk, or (null) from its source.
typedef ChapterPages = ({Gallery gallery, List<LocalPage>? pages});

/// The chapter before or after one, by its name, and its pages once asked for.
class Neighbour {
  final String label;
  final Future<ChapterPages> Function() load;

  /// Chapter numbers missing between the two.
  final List<(int, int)> missing;
  const Neighbour({required this.label, required this.load, this.missing = const []});
}

/// Finds the chapter after ([direction] 1) or before (-1) [chapter]; null where there is none.
typedef FindNeighbour = Future<Neighbour?> Function(Gallery chapter, int direction);

/// What there is after the last chapter known: another one by now, or why there's none.
class Ending {
  final Neighbour? next;

  /// The site was asked, and has nothing newer.
  final bool upToDate;

  /// When the last chapter came out.
  final DateTime? posted;

  /// Later chapters the chapter filter hides.
  final int hidden;

  /// The site that didn't answer.
  final String? silent;
  const Ending({this.next, this.upToDate = false, this.posted, this.hidden = 0, this.silent});
}

/// Looks past the last chapter known; [stop] when the reader no longer wants to know.
typedef FindEnding = Future<Ending> Function(Gallery chapter, Stop stop);

typedef RecordPage = void Function(Gallery chapter, int page, {double? within, bool quiet});

/// One chapter in the reader.
class ReadChapter {
  final Gallery gallery;
  final List<LocalPage>? pages;
  final ReaderSession session;
  final String label;

  /// The code its pages are fetched by ([Source.codeId]), the same while it's open: an update
  /// meanwhile doesn't load again what is being read.
  final String? codeId;

  /// Its pages still loading stop here once it isn't wanted.
  final stop = Stop();

  ReadChapter(ChapterPages c, {String label = '', int start = 0, this.codeId})
      : gallery = c.gallery,
        label = c.gallery.chapterTitle.isNotEmpty ? c.gallery.chapterTitle : label,
        pages = c.pages,
        session = ReaderSession(seriesKey: c.gallery.seriesKey, count: c.pages?.length ?? c.gallery.pages, start: start);

  int get count => session.count;

  /// Chapter numbers missing between the chapter before and this one.
  List<(int, int)> missing = const [];
}

enum EdgeState { finding, found, loading, failed, none }

/// What lies past the first or the last chapter loaded.
class Edge {
  EdgeState state = EdgeState.finding;
  Neighbour? link;
  Object? error;

  /// Past the last chapter, once looked for.
  Ending? ending;
}

sealed class Slot {
  const Slot();
}

/// A page in continuous mode; where pages turn, a spread: a page, or two side by side, with
/// the strips joined to them.
final class PageSlot extends Slot {
  final ReadChapter chapter;
  final List<int> pages;
  const PageSlot(this.chapter, this.pages);
}

/// Between two chapters on the strip, or past the first or the last one loaded ([before] or [after]
/// null). Where pages turn, a chapter's last page is followed by the next one's first.
final class GapSlot extends Slot {
  final ReadChapter? before, after;
  const GapSlot(this.before, this.after);

  @override
  bool operator ==(Object other) => other is GapSlot && identical(other.before, before) && identical(other.after, after);

  @override
  int get hashCode => Object.hash(identityHashCode(before), identityHashCode(after));
}

/// What the reader reads, apart from drawing it: a run of chapters, one after the other; where the reader is in it; and the chapters before and after, found and
/// loaded as the reader nears them. Without [find] it holds one chapter and no gaps.
class Reading extends ChangeNotifier {
  Reading(ChapterPages first, {int start = 0, this._within, String label = '', this.find, this.ending, required this.record, this.sizeOf, this.codeOf, this.seen = _seenAlways, bool Function()? runOn})
      : _runOn = runOn ?? _always {
    final c = _sized(ReadChapter(first, label: label, start: start, codeId: codeOf?.call(first.gallery)));
    chapters.add(c);
    _chapter = c;
    if (find == null) {
      before.state = after.state = EdgeState.none;
    } else {
      _find(-1);
      _find(1);
    }
    _build();
  }

  static bool _always() => true;
  static bool _seenAlways(ReadChapter _, int _) => true;

  final FindNeighbour? find;
  final FindEnding? ending;
  final RecordPage record;

  /// A page's size in the file, when it was seen before: a chapter opened again has its pages'
  /// heights from the start.
  final Size? Function(ReadChapter chapter, int page)? sizeOf;

  /// Names the code a chapter's pages would be fetched by now (see [ReadChapter.codeId]).
  final String? Function(Gallery g)? codeOf;

  /// Whether a page can be read: loaded, or failed for good. Until then it isn't the reader's place;
  /// [arrived] says when it is.
  final bool Function(ReadChapter chapter, int page) seen;

  ReadChapter _sized(ReadChapter c) {
    if (sizeOf case final of?) {
      for (var i = 0; i < c.count; i++) {
        if (of(c, i) case final size?) c.session.sizes[i] = size;
      }
      c.session.sizesKnown();
    }
    return c;
  }

  /// Whether reading runs on into the next chapter, or stops at the gap before it.
  final bool Function() _runOn;

  final chapters = <ReadChapter>[];
  final before = Edge(), after = Edge();

  /// Told how many slots came in front of those there were, so the view stays where it was.
  void Function(int slots)? onPrepended;

  /// Told when the chapters were replaced by another, which opens at its start.
  void Function()? onReplaced;

  late ReadChapter _chapter;
  GapSlot? _gap;
  bool _gone = false;

  ReadChapter get chapter => _chapter;
  int get page => _chapter.session.page;

  /// How far down the page the strip is ([Spot.within]); null where pages turn, and at a page
  /// opened from its top.
  double? get within => _within;
  double? _within;
  bool _unrecorded = false;

  /// The page turned to is recorded once it's [seen]; whether that's [_record]'s `quiet`.
  bool? _awaited;

  /// Where a jump left from, to go back to, until the chapter changes.
  ({int page, double? within})? get jumpedFrom => _jumpedFrom;
  ({int page, double? within})? _jumpedFrom;

  /// A jump landed on the chapter's end: a look, which is neither saved as the place nor counts as
  /// reading it until the reader goes on from there.
  bool _looking = false;

  /// The last turn went to the page before.
  bool _back = false;

  /// The gap being read, when the reader is between chapters.
  GapSlot? get gap => _gap;

  /// Reading runs on into the next chapter; else it waits at the gap before it.
  bool get runsOn => _runOn();

  /// More than one chapter can be read in a row: there are gaps.
  bool get chained => find != null;

  Edge edge(int direction) => direction > 0 ? after : before;

  // --- Slots

  List<Slot> slots = const [];
  final _first = <ReadChapter, int>{};
  bool _paged = false;
  ({bool two, bool coverAlone, bool joinStrips}) _how = (two: false, coverAlone: false, joinStrips: false);

  /// Lays the chapters out: a page a slot in continuous mode, else a spread a slot. True when
  /// the slots changed, so the one being read may have moved.
  bool arrange({required bool paged, bool two = false, bool coverAlone = false, bool joinStrips = false}) {
    var changed = paged != _paged;
    _paged = paged;
    _how = (two: two, coverAlone: coverAlone, joinStrips: joinStrips);
    if (paged) {
      for (final c in chapters) {
        if (_layOut(c)) changed = true;
      }
    }
    if (changed) _build();
    return changed;
  }

  bool _layOut(ReadChapter c) => c.session.layOut(two: _how.two, coverAlone: _how.coverAlone, joinStrips: _how.joinStrips);

  void _build() {
    final out = <Slot>[];
    _first.clear();
    if (chained) out.add(GapSlot(null, chapters.first));
    for (final (k, c) in chapters.indexed) {
      // An empty chapter has only its gaps to show for it.
      if (k > 0 && (!_paged || chapters[k - 1].count == 0 || c.count == 0)) out.add(GapSlot(chapters[k - 1], c));
      _first[c] = out.length;
      if (_paged) {
        for (final s in c.session.spreads) {
          out.add(PageSlot(c, s));
        }
      } else {
        for (var i = 0; i < c.count; i++) {
          out.add(PageSlot(c, [i]));
        }
      }
    }
    if (chained) out.add(GapSlot(chapters.last, null));
    slots = out;
    if (_gap != null && !out.contains(_gap)) _gap = null;
  }

  /// The gap where [_gap] was filled: [c] came in past an end. Where no gap is left between, its
  /// nearest page takes the gap's place.
  void _filled(ReadChapter c, GapSlot between) {
    if (slots.contains(between)) {
      _gap = between;
    } else {
      _moveTo(c, identical(c, between.after) ? 0 : c.count - 1, null);
    }
  }

  /// The slot being read.
  int get at => _gap != null ? slots.indexOf(_gap!) : slotOf(_chapter, page);

  int slotOf(ReadChapter c, int page) {
    final from = _first[c] ?? 0;
    if (c.count == 0) return from;
    return from + (_paged ? c.session.spreadOf(page) : page.clamp(0, c.count - 1));
  }

  // --- Where the reader is

  /// Slot [i] is the one being read: a swipe landed on it, or the strip scrolled it across the
  /// middle, [within] of the way down it. A gap counts as the end of the chapter before it, or the
  /// start of the one after.
  void show(int i, {double? within}) {
    if (i < 0 || i >= slots.length) return;
    if (within == null && i == at) return;
    switch (slots[i]) {
      case PageSlot(:final chapter, :final pages):
        _moveTo(chapter, pages.first, null, within);
      case final GapSlot g:
        final b = g.before;
        b != null ? _moveTo(b, b.count - 1, g) : _moveTo(g.after!, 0, g);
    }
  }

  /// To [page] of the chapter being read, at its top or [within] it.
  void turnTo(int page, {double? within}) => _moveTo(_chapter, page.clamp(0, _chapter.count > 0 ? _chapter.count - 1 : 0), null, within);

  /// Skips to [page] of the chapter being read: the slider, the first and last page keys.
  void jumpTo(int page) {
    final to = page.clamp(0, _chapter.count > 0 ? _chapter.count - 1 : 0);
    if (to == this.page && _gap == null) return;
    final from = _jumpedFrom ?? (page: this.page, within: _within);
    _moveTo(_chapter, to, null, null, true);
    _jumpedFrom = from.page == to ? null : from;
    notifyListeners();
  }

  /// Back to where the reader was before jumping.
  void jumpBack() {
    final to = _jumpedFrom;
    if (to == null) return;
    _jumpedFrom = null;
    turnTo(to.page, within: to.within);
    notifyListeners();
  }

  void _moveTo(ReadChapter c, int p, GapSlot? gap, [double? within, bool jump = false]) {
    if (identical(c, _chapter) && p == page && gap == _gap) {
      _unrecorded = !_looking && (_unrecorded || within != _within);
      _within = within;
      return;
    }
    final was = at;
    final from = chapters.indexOf(_chapter), to = chapters.indexOf(c);
    // Read on past a chapter: the ones passed were read to their end.
    for (var k = from; k < to; k++) {
      final passed = chapters[k];
      if (passed.count > 0 && !(k == from && _readTo == passed.count - 1 && !_looking && _awaited == null)) record(passed.gallery, passed.count - 1, quiet: true);
    }
    // Back there by turning pages, there's nowhere to go back to.
    if (!identical(c, _chapter) || !jump && p == _jumpedFrom?.page) _jumpedFrom = null;
    // Scrolled a little, the strip shows the gap after a short last page: still the look.
    final stays = _looking && !_paged && gap != null && identical(c, _chapter) && p == page;
    _chapter = c;
    _gap = gap;
    _within = within;
    c.session.turnTo(p);
    _looking = stays || jump && c.count > 1 && _readTo == c.count - 1;
    // A strip scrolled fast passes several pages at once; any other move that far is a jump.
    _back = within != null ? at < was : was - at == 1;
    _record(quiet: true);
    _reach();
    notifyListeners();
  }

  /// The page to record: a spread with the chapter's last page on it is the chapter's end.
  int get _readTo {
    final last = _chapter.count - 1;
    return _paged && last > page && _chapter.session.spreadOf(page) == _chapter.session.spreadOf(last) ? last : page;
  }

  /// Records where the reader is, heard at once.
  void recordNow() => _record();

  /// Whether a turn by [d] from slot [i] leaves its chapter, or has nowhere to go: where a held key
  /// stops.
  bool leaves(int i, int d) {
    final to = i + d;
    if (to < 0 || to >= slots.length) return true;
    return switch ((slots[i], slots[to])) {
      (PageSlot a, PageSlot b) => !identical(a.chapter, b.chapter),
      (GapSlot _, PageSlot _) => false,
      _ => true,
    };
  }

  /// Records how far down the page the reader is, if that moved since the page was recorded.
  void recordWithin() => _unrecorded ? _record(quiet: true) : null;

  void _record({bool quiet = false}) {
    _unrecorded = false;
    _awaited = null;
    if (_looking) return;
    // Of two pages side by side, the one that's there.
    final last = _readTo, at = last == page || seen(_chapter, last) ? last : page;
    final there = _chapter.count == 0 || seen(_chapter, at);
    if (at != last || !there) _awaited = quiet;
    if (!there) return;
    record(_chapter.gallery, at, within: _within, quiet: quiet);
  }

  /// Page [i] of [c] is now [seen].
  void arrived(ReadChapter c, int i) {
    final quiet = _awaited;
    if (quiet != null && identical(c, _chapter) && (i == page || i == _readTo)) _record(quiet: quiet);
  }

  /// Loads the chapter next to the reader's position when it is near enough to read on into it.
  void _reach() {
    if (!chained) return;
    final near = identical(_chapter, chapters.last) && (page >= _chapter.count - 3 || _gap?.after == null && _gap != null);
    if (near && ending != null && after.state == EdgeState.none && after.ending == null) _lookPast();
    if (!_runOn()) return;
    if (near) _load(1);
    if (identical(_chapter, chapters.first) && _gap != null && _gap!.before == null) _load(-1);
  }

  // --- The chapters around

  /// Near the end of the last chapter known: is there another by now?
  Future<void> _lookPast() async {
    final from = chapters.last;
    after.state = EdgeState.finding;
    notifyListeners();
    final Ending found;
    try {
      found = await ending!(from.gallery, from.stop);
    } on Stopped {
      return;
    }
    if (_gone || !identical(from, chapters.last)) return;
    after
      ..ending = found
      ..link = found.next
      ..state = found.next == null ? EdgeState.none : EdgeState.found;
    notifyListeners();
    _reach();
  }

  Future<void> _find(int d) async {
    final e = edge(d), from = d > 0 ? chapters.last : chapters.first;
    e
      ..state = EdgeState.finding
      ..link = null
      ..ending = null
      ..error = null;
    try {
      final n = await find!(from.gallery, d);
      if (_gone || !identical(from, d > 0 ? chapters.last : chapters.first)) return;
      e
        ..link = n
        ..state = n == null ? EdgeState.none : EdgeState.found;
      if (d < 0 && n != null) from.missing = n.missing;
    } on Exception catch (err) {
      if (_gone || !identical(from, d > 0 ? chapters.last : chapters.first)) return;
      e
        ..state = EdgeState.failed
        ..error = err;
    }
    notifyListeners();
    _reach();
  }

  Future<ReadChapter?> _fetch(int d) async {
    final e = edge(d), link = e.link;
    if (e.state != EdgeState.found || link == null) return null;
    e.state = EdgeState.loading;
    notifyListeners();
    try {
      final got = await link.load();
      if (_gone || !identical(e.link, link)) return null;
      final c = _sized(ReadChapter(got, label: link.label, codeId: codeOf?.call(got.gallery)));
      if (d > 0) c.missing = link.missing;
      return c;
    } on Exception catch (err) {
      if (_gone || !identical(e.link, link)) return null;
      e
        ..state = EdgeState.failed
        ..error = err;
      notifyListeners();
      return null;
    }
  }

  Future<void> _load(int d) async {
    final c = await _fetch(d);
    if (c == null) return;
    if (_paged) _layOut(c);
    if (d > 0) {
      final last = chapters.last, waited = _gap == GapSlot(last, null);
      chapters.add(c);
      _build();
      if (waited) _filled(c, GapSlot(last, c));
    } else {
      final had = slots.length, next = chapters.first, waited = _gap == GapSlot(null, next);
      chapters.insert(0, c);
      _build();
      if (waited) _filled(c, GapSlot(c, next));
      onPrepended?.call(slots.length - had);
    }
    _find(d);
    notifyListeners();
  }

  /// Opens the chapter past an end in place of those loaded: where reading stops at a gap, and
  /// the reader chooses to go on.
  Future<void> open(int direction) async {
    if (await _fetch(direction) case final c?) _replace(c);
  }

  /// To another chapter, picked by the reader: those between are neither loaded nor read.
  void goTo(ChapterPages chapter, {String label = '', int start = 0, double? within}) {
    if (_gone) return;
    recordWithin();
    _replace(_sized(ReadChapter(chapter, label: label, start: start, codeId: codeOf?.call(chapter.gallery))), within);
  }

  void _replace(ReadChapter c, [double? within]) {
    for (final old in chapters) {
      old.stop.stop();
    }
    if (_paged) _layOut(c);
    chapters
      ..clear()
      ..add(c);
    _chapter = c;
    _gap = null;
    _within = within;
    _jumpedFrom = null;
    _looking = false;
    _build();
    recordNow();
    _find(-1);
    _find(1);
    onReplaced?.call();
    notifyListeners();
  }

  /// Tries again where finding or loading the chapter past an end failed.
  void retry(int direction) {
    final e = edge(direction);
    if (direction > 0 && e.state == EdgeState.none && e.ending?.silent != null) {
      e.ending = null;
      _reach();
      return;
    }
    if (e.state != EdgeState.failed) return;
    if (e.link == null) {
      _find(direction);
    } else {
      e.state = EdgeState.found;
      _runOn() ? _load(direction) : open(direction);
    }
  }

  /// The pages to hold ready, nearest first: those being read, whole turns with [n] pages or more
  /// the way the reader goes, and the one turn the other way. Those being read too: scrolled fast,
  /// a strip comes to a page before it has built it.
  Iterable<(ReadChapter, int)> near(int n) sync* {
    if (n == 0) return;
    if (slots[at] case PageSlot(:final chapter, :final pages)) yield* [for (final p in pages) (chapter, p)];
    yield* _turns(_back ? -1 : 1, n);
    yield* _turns(_back ? 1 : -1, 1);
  }

  Iterable<(ReadChapter, int)> _turns(int d, int n) sync* {
    var left = n;
    for (var i = at + d; left > 0 && i >= 0 && i < slots.length; i += d) {
      if (slots[i] case PageSlot(:final chapter, :final pages)) {
        for (final p in pages) {
          yield (chapter, p);
        }
        left -= pages.length;
      }
    }
  }

  // --- Continuous mode's strip

  var _sizes = 0;
  List<double>? _sums;
  Object? _sumsFor;

  /// Notes the size in the file of [chapter]'s page [i]. False when it was known already.
  bool measured(ReadChapter chapter, int i, Size size) {
    if (!chapter.session.measured(i, size)) return false;
    _sizes++;
    return true;
  }

  /// Slot [i]'s height on the strip with its gap; [gapHeight] for one between chapters.
  double extentOf(int i, StripLayout l, double gapHeight) => switch (slots[i]) {
        PageSlot(:final chapter, :final pages) => chapter.session.extent(pages.first, l),
        GapSlot() => gapHeight,
      };

  List<double> _prefix(StripLayout l, double gapHeight) {
    final key = (slots, l, gapHeight, _sizes);
    if (_sums != null && _sumsFor == key) return _sums!;
    final s = List<double>.filled(slots.length + 1, 0);
    for (var i = 0; i < slots.length; i++) {
      s[i + 1] = s[i] + extentOf(i, l, gapHeight);
    }
    _sumsFor = key;
    return _sums = s;
  }

  /// Where slot [i] starts on the strip.
  double offsetOf(int i, StripLayout l, double gapHeight) => _prefix(l, gapHeight)[i.clamp(0, slots.length)];

  /// Where the strip scrolls to show what's being read, in a view [view] high: the page's top, or
  /// what was in the middle of the screen back in the middle.
  double offsetToRead(double view, StripLayout l, double gapHeight) {
    final i = at, top = offsetOf(i, l, gapHeight), w = _within;
    if (w == null || _gap != null) return top;
    final y = top + w * extentOf(i, l, gapHeight) - view / 2;
    return y > 0 ? y : 0;
  }

  /// How far down slot [i] the middle of a view [view] high is, scrolled to [offset].
  double withinAt(double offset, double view, int i, StripLayout l, double gapHeight) =>
      ((offset + view / 2 - offsetOf(i, l, gapHeight)) / extentOf(i, l, gapHeight)).clamp(0.0, 1.0);

  /// The slot at [y] on the strip.
  int slotAt(double y, StripLayout l, double gapHeight) {
    final s = _prefix(l, gapHeight);
    var lo = 0, hi = slots.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (s[mid] <= y) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// The slot being read with the strip scrolled to [offset] of [end], in a view [view] high:
  /// the one across the middle, the first at the top and the last at the end, however short the
  /// slots there are.
  int slotShown(double offset, double view, double end, StripLayout l, double gapHeight) {
    if (offset >= end - 1) return slots.length - 1;
    if (offset <= 0 && chained) return 0;
    return slotAt(offset + view / 2, l, gapHeight);
  }

  @override
  void dispose() {
    _gone = true;
    for (final c in chapters) {
      c.stop.stop();
    }
    super.dispose();
  }
}
