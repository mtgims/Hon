import 'dart:async';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading.dart';

/// A series of chapters numbered 1 to [n], [pages] pages each, whose neighbours are found and
/// loaded when the test lets them.
class _Series {
  final int n, pages;
  _Series(this.n, {this.pages = 5});

  late final series = Gallery(source: 'none', id: 's', title: 'S', kind: 'series', chapters: [
    for (var i = 1; i <= n; i++) Chapter(id: 'c$i', title: '', number: i.toDouble(), pages: pages),
  ]);
  Gallery chapter(int i) => series.chapterOf(series.chapters[i - 1]);
  int numberOf(Gallery g) => series.chapters.indexWhere((c) => g.key == series.chapterOf(c).key) + 1;

  final finds = <(int, int)>[];
  final loads = <int>[];
  final loading = <int, Completer<void>>{};

  /// Loads wait for [hold] until released.
  bool hold = false;

  Future<Neighbour?> find(Gallery from, int d) async {
    final i = numberOf(from) + d;
    finds.add((numberOf(from), d));
    if (i < 1 || i > n) return null;
    return Neighbour(
      label: 'Chapter $i',
      load: () async {
        loads.add(i);
        if (hold) await (loading[i] = Completer<void>()).future;
        return (gallery: chapter(i), pages: null);
      },
    );
  }

  final recorded = <(int, int)>[];
  final spots = <(int, double?)>[];
  void record(Gallery g, int page, {double? within, bool quiet = false}) {
    recorded.add((numberOf(g), page));
    spots.add((page, within));
  }

  /// Pages not here yet, by chapter and page.
  final coming = <(int, int)>{};

  Reading open(int i, {int start = 0, bool Function()? runOn, FindEnding? ending}) =>
      Reading((gallery: chapter(i), pages: null),
          start: start, label: 'Chapter $i', find: find, record: record, seen: (c, p) => !coming.contains((numberOf(c.gallery), p)), runOn: runOn, ending: ending);
}

Future<void> idle() => Future<void>.delayed(Duration.zero);

String describe(Reading r) => [
      for (final s in r.slots)
        switch (s) {
          PageSlot(:final chapter, :final pages) => '${chapter.label.split(' ').last}:${pages.join('+')}',
          GapSlot(:final before, :final after) => '|${before?.label.split(' ').last ?? ''}-${after?.label.split(' ').last ?? ''}|',
        },
    ].join(' ');

void main() {
  const l = (viewWidth: 100.0, maxWidth: 100.0, wideFull: true, gap: 0.0, zoom: 1.0);

  test('one gallery alone has its pages and no gaps', () {
    final g = Gallery(source: 'none', id: 'g', title: 'G', pages: 3);
    final r = Reading((gallery: g, pages: null), record: (_, _, {within, quiet = false}) {});
    expect(describe(r..arrange(paged: false)), ':0 :1 :2');
    expect(r.edge(1).state, EdgeState.none);
  });

  test('chapters follow one another, with a gap between on the strip', () async {
    final s = _Series(3, pages: 3), r = s.open(1, start: 0);
    r.arrange(paged: false);
    expect(describe(r), '|-1| 1:0 1:1 1:2 |1-|');
    await idle();
    expect(s.loads, [2], reason: 'three pages from the end of the last chapter loaded, the next one loads');
    expect(r.edge(1).link?.label, 'Chapter 3');
    expect(r.edge(-1).state, EdgeState.none);
    expect(describe(r), '|-1| 1:0 1:1 1:2 |1-2| 2:0 2:1 2:2 |2-|');
    r.arrange(paged: true, two: true, coverAlone: true);
    expect(describe(r), '|-1| 1:0 1:1+2 2:0 2:1+2 |2-|', reason: 'where pages turn, straight into the next chapter');
  });

  test('reading on into the next chapter records the one left as read to its end', () async {
    final s = _Series(3), r = s.open(1, start: 0);
    r.arrange(paged: false);
    await idle();
    r.show(r.slotOf(r.chapter, 3));
    await idle();
    final second = r.chapters[1];
    r.show(r.slotOf(second, 1));
    expect(s.recorded, [(1, 3), (1, 4), (2, 1)], reason: 'page 4 was skipped by a fast scroll, still read to its end');
    expect((r.chapter, r.page), (second, 1));
  });

  test("a spread with the chapter's last page on it is recorded as its end, and its number stays the first's", () async {
    final s = _Series(1, pages: 5), r = s.open(1, start: 0);
    r.arrange(paged: true, two: true, coverAlone: true);
    r.show(r.slotOf(r.chapter, 1));
    r.show(r.slotOf(r.chapter, 3));
    expect(s.recorded, [(1, 1), (1, 4)]);
    expect(r.page, 3);
  });

  test('a page turned to is the place once it is there, not before', () {
    final s = _Series(1, pages: 9), r = s.open(1)..arrange(paged: true);
    s.coming.addAll([(1, 2), (1, 3), (1, 4)]);
    r
      ..show(r.at + 1)
      ..show(r.at + 1)
      ..show(r.at + 1)
      ..show(r.at + 1)
      ..recordWithin();
    expect(s.recorded, [(1, 1)], reason: 'pages 2 to 4 never came');
    s.coming.clear();
    r.arrived(r.chapter, 2);
    expect(s.recorded, [(1, 1)], reason: 'turned past before it came');
    r.arrived(r.chapter, 4);
    r.arrived(r.chapter, 4);
    expect(s.recorded, [(1, 1), (1, 4)]);
  });

  test('of two pages side by side, the first alone is the place until the last one comes', () {
    final s = _Series(1, pages: 5), r = s.open(1)..arrange(paged: true, two: true, coverAlone: true);
    s.coming.addAll([(1, 3), (1, 4)]);
    r.show(r.slotOf(r.chapter, 3));
    expect(s.recorded, isEmpty);
    s.coming.remove((1, 3));
    r.arrived(r.chapter, 3);
    expect(s.recorded, [(1, 3)], reason: "the chapter's end isn't there yet");
    s.coming.clear();
    r.arrived(r.chapter, 4);
    expect(s.recorded, [(1, 3), (1, 4)]);
  });

  test('read on into the next chapter, the one left is read even if its last page never came', () async {
    final s = _Series(2), r = s.open(1, start: 3)..arrange(paged: true);
    await idle();
    s.coming.add((1, 4));
    r.show(r.at + 1);
    await idle();
    r.show(r.slotOf(r.chapters[1], 0));
    expect(s.recorded, [(1, 4), (2, 0)]);
  });

  test("a jump to the chapter's end is a look: not the place, nor read, until the reader goes on", () async {
    final s = _Series(2), r = s.open(1, start: 1);
    r.arrange(paged: true);
    await idle();
    s.recorded.clear();
    r.jumpTo(4);
    r.recordWithin();
    expect(r.page, 4);
    expect(s.recorded, isEmpty);
    r.jumpBack();
    expect((r.page, r.jumpedFrom), (1, null));
    expect(s.recorded, [(1, 1)]);

    r.jumpTo(4);
    await idle();
    await idle();
    s.recorded.clear();
    r.show(r.at + 1);
    expect(s.recorded, [(1, 4), (2, 0)], reason: 'read on into the next chapter from there');
    expect(r.jumpedFrom, isNull);
  });

  test('a jump elsewhere is the place, and goes back to where the first one left from', () async {
    final s = _Series(1, pages: 20), r = s.open(1, start: 3);
    r.arrange(paged: true);
    s.recorded.clear();
    r.jumpTo(9);
    r.show(r.at + 1);
    expect(s.recorded, [(1, 9), (1, 10)]);
    r.jumpTo(15);
    expect(r.jumpedFrom?.page, 3, reason: 'pages turned and a second jump keep it');
    r.jumpBack();
    expect(r.page, 3);
    r.show(r.at + 1);
    expect(r.jumpedFrom, isNull, reason: 'turning pages never brings it up');
    r.jumpTo(5);
    r.show(r.at - 1);
    expect(r.jumpedFrom, isNull, reason: 'back on page 4 by itself');
  });

  test('on the strip, a look at a short last page stays one when it scrolls a little', () async {
    final s = _Series(1), r = s.open(1, start: 1);
    r.arrange(paged: false);
    await idle();
    s.recorded.clear();
    r.jumpTo(4);
    r.show(r.at, within: .6);
    r.show(r.slots.length - 1, within: .2);
    r.recordWithin();
    expect(s.recorded, isEmpty);
    r.show(r.slotOf(r.chapter, 3), within: .5);
    expect(s.recorded, [(1, 3)]);
    r.show(r.slotOf(r.chapter, 4), within: .5);
    expect(s.recorded.last, (1, 4), reason: 'scrolled to, it is read');
  });

  test('near the end of the last chapter its site is asked once, and a new chapter is read on into', () async {
    final s = _Series(2), asked = <int>[];
    final answer = Completer<Ending>();
    final r = s.open(1, start: 4, ending: (g, _) {
      asked.add(s.numberOf(g));
      return answer.future;
    });
    r.arrange(paged: true);
    await idle();
    await idle();
    expect(asked, isEmpty, reason: 'chapter 2 comes after');
    r.show(r.slotOf(r.chapters.last, 0));
    await idle();
    expect(asked, isEmpty, reason: 'four more pages');
    r.show(r.slotOf(r.chapters.last, 2));
    r.show(r.slots.length - 1);
    expect(asked, [2]);
    expect(r.edge(1).state, EdgeState.finding, reason: 'at the end, it waits for the answer');
    final third = Gallery(source: 'none', id: 's', title: 'S', kind: 'series', chapter: 'c3', pages: 5);
    answer.complete(Ending(next: Neighbour(label: 'Chapter 3', load: () async => (gallery: third, pages: null))));
    await idle();
    await idle();
    await idle();
    expect((r.chapter.label, r.page), ('Chapter 3', 0));
  });

  test("with nothing newer the end says so, and Retry asks again a site that didn't answer", () async {
    final s = _Series(1);
    var answers = [const Ending(silent: 'Site'), const Ending(upToDate: true)];
    final r = s.open(1, start: 3, ending: (_, _) async => answers.removeAt(0));
    r.arrange(paged: true);
    await idle();
    await idle();
    expect((r.edge(1).state, r.edge(1).ending?.silent), (EdgeState.none, 'Site'));
    r.retry(1);
    await idle();
    expect(r.edge(1).ending?.upToDate, isTrue);
    r.show(r.slots.length - 1);
    r.show(r.slotOf(r.chapter, 0));
    r.show(r.slots.length - 1);
    await idle();
    expect(answers, isEmpty, reason: 'asked no more');
  });

  test('a gap counts as the end of the chapter before it', () async {
    final s = _Series(2, pages: 4), r = s.open(1);
    r.arrange(paged: true);
    await idle();
    r.show(r.slots.indexOf(GapSlot(r.chapter, null)));
    expect(s.recorded.last, (1, 3));
    expect(r.gap, isNotNull);
    await idle();
    expect(r.chapters, hasLength(2), reason: 'the gap after the last chapter loads the next');
    expect((r.gap, r.chapter.label, r.page), (null, 'Chapter 2', 0), reason: 'its first page takes the place of the wait');
    expect(describe(r), '|-1| 1:0 1:1 1:2 1:3 2:0 2:1 2:2 2:3 |2-|');
    expect(r.at, 5, reason: 'the slot it waited in');
    expect(s.recorded, contains((1, 3)));
  });

  test('where pages turn, waiting for the chapter before ends on its last page', () async {
    final s = _Series(2, pages: 3), r = s.open(2);
    r.arrange(paged: true);
    var moved = 0;
    r.onPrepended = (n) => moved += n;
    await idle();
    r.show(0);
    await idle();
    expect((r.gap, r.chapter.label, r.page), (null, 'Chapter 1', 2));
    expect((r.at, moved), (3, 3));
  });

  test('from the gap between two chapters on the strip, turning pages starts at the end of the first', () async {
    final s = _Series(2, pages: 3), r = s.open(1)..arrange(paged: false);
    await idle();
    r.show(r.slots.indexOf(GapSlot(r.chapters[0], r.chapters[1])));
    expect(r.gap, isNotNull);
    r.arrange(paged: true);
    expect((r.gap, r.chapter.label, r.page, r.at), (null, 'Chapter 1', 2, 3));
  });

  test('the chapter before loads at the top, in front, and the reader stays where it was', () async {
    final s = _Series(3), r = s.open(2, start: 0);
    r.arrange(paged: false);
    var moved = 0;
    r.onPrepended = (n) => moved += n;
    await idle();
    expect(s.loads, isEmpty, reason: 'nothing loads before it is reached');
    r.show(0);
    await idle();
    expect(s.loads, [1]);
    expect(moved, 6, reason: 'a gap and five pages');
    expect(describe(r).split(' ').take(2), ['|-1|', '1:0']);
    expect(r.at, r.slots.indexOf(GapSlot(r.chapters[0], r.chapters[1])), reason: 'the gap read is now the one between');
  });

  test('where reading does not run on, a gap waits, and opening replaces the chapters', () async {
    final s = _Series(3), r = s.open(1, runOn: () => false);
    r.arrange(paged: false);
    var replaced = 0;
    r.onReplaced = () => replaced++;
    await idle();
    r.show(r.slots.length - 1);
    await idle();
    expect(s.loads, isEmpty);
    await r.open(1);
    expect(replaced, 1);
    expect(describe(r), '|-2| 2:0 2:1 2:2 2:3 2:4 |2-|');
    expect((r.chapter.label, r.page), ('Chapter 2', 0));
  });

  test('a chapter still loading when the reader closes is dropped', () async {
    final s = _Series(2)..hold = true;
    final r = s.open(1, start: 4)..arrange(paged: false);
    var heard = 0;
    r.addListener(() => heard++);
    await idle();
    expect(r.edge(1).state, EdgeState.loading);
    final before = heard;
    r.dispose();
    s.loading[2]!.complete();
    await idle();
    expect(r.chapters, hasLength(1));
    expect(heard, before, reason: 'nothing heard after closing');
  });

  test('a failed load says why and loads again on retry', () async {
    var fail = true;
    final r = Reading((gallery: Gallery(source: 'none', id: 'a', title: 'A', pages: 2), pages: null),
        start: 1,
        find: (g, d) async => d < 0
            ? null
            : Neighbour(label: 'B', load: () async => fail ? throw Exception('offline') : (gallery: Gallery(source: 'none', id: 'b', title: 'B', pages: 2), pages: null)),
        record: (_, _, {within, quiet = false}) {});
    r.arrange(paged: false);
    await idle();
    r.show(r.slotOf(r.chapter, 1));
    await idle();
    expect((r.edge(1).state, '${r.edge(1).error}'), (EdgeState.failed, 'Exception: offline'));
    fail = false;
    r.retry(1);
    await idle();
    expect(r.chapters.map((c) => c.gallery.id), ['a', 'b']);
  });

  test('the strip: where each slot starts, and the one being read', () async {
    final s = _Series(2, pages: 2), r = s.open(1, start: 1)..arrange(paged: false);
    r.measured(r.chapter, 0, const Size(100, 300));
    r.measured(r.chapter, 1, const Size(100, 20));
    await idle();
    // Slots: gap 50, 300, 20, gap 50, then chapter 2 as A4 (141.4 each), gap 50.
    expect(describe(r), '|-1| 1:0 1:1 |1-2| 2:0 2:1 |2-|');
    expect(r.offsetOf(1, l, 50), 50);
    expect(r.offsetOf(3, l, 50), 370);
    expect(r.slotAt(369, l, 50), 2);
    expect(r.slotShown(0, 200, 1000, l, 50), 0, reason: 'at the top: the gap above');
    expect(r.slotShown(260, 200, 1000, l, 50), 2, reason: 'the short page across the middle');
    expect(r.slotShown(1000, 200, 1000, l, 50), 6, reason: 'at the end: the last');
  });

  test('the place on a tall page is kept, saved when it moved, and comes back to the middle of the screen', () async {
    final s = _Series(1, pages: 3), r = s.open(1, start: 1)..arrange(paged: false);
    r.measured(r.chapter, 0, const Size(100, 200));
    r.measured(r.chapter, 1, const Size(100, 1000));
    await idle();
    // Slots: gap 50, 200, 1000, then page 3. Page 2 runs from 250 to 1250.
    expect(r.offsetToRead(200, l, 50), 250, reason: 'opened from its top');
    expect(r.withinAt(650, 200, 2, l, 50), 0.5, reason: '750 is in the middle of the screen');
    r.show(2, within: 0.5);
    expect(s.spots, isEmpty, reason: 'not at every step of a scroll');
    r
      ..recordWithin()
      ..recordWithin();
    expect(s.spots, [(1, 0.5)]);
    expect(r.offsetToRead(200, l, 50), 650);
    // The same spot on a screen twice as wide.
    expect(r.offsetToRead(200, (viewWidth: 200.0, maxWidth: 100.0, wideFull: true, gap: 0.0, zoom: 1.0), 50), 1350);
    r.turnTo(1);
    expect(r.offsetToRead(200, l, 50), 250, reason: 'asked for the page, at its top');
  });

  test('pages ahead run on into the next chapter', () async {
    final s = _Series(2, pages: 3), r = s.open(1, start: 1)..arrange(paged: false);
    await idle();
    r.show(r.slotOf(r.chapter, 1));
    await idle();
    expect([for (final (c, p) in r.near(3)) '${c.label}:$p'], ['Chapter 1:1', 'Chapter 1:2', 'Chapter 2:0', 'Chapter 2:1', 'Chapter 1:0']);
  });

  test('a strip loads the way it is scrolled, and keeps the page it came from', () async {
    final s = _Series(1, pages: 12), r = s.open(1, start: 6)..arrange(paged: false);
    await idle();
    List<int> near(int n) => [for (final (_, p) in r.near(n)) p];
    expect(near(3), [6, 7, 8, 9, 5]);
    r.show(r.at - 1, within: .9);
    expect(near(3), [5, 4, 3, 2, 6]);
    r.show(r.at - 3, within: .5);
    expect(r.page, 2);
    expect(near(3), [2, 1, 0, 3], reason: 'scrolled past several at once, not jumped');
    r.show(r.at + 3, within: .1);
    expect(near(3), [5, 6, 7, 8, 4]);
    expect(near(0), isEmpty);
  });

  test('where pages turn, whole turns load the way the reader goes, and the one turned from stays', () async {
    final s = _Series(1, pages: 12), r = s.open(1, start: 4);
    // Each odd one is the strip of the page before it.
    for (var i = 0; i < 12; i++) {
      r.measured(r.chapter, i, Size(100, i.isOdd ? 10 : 150));
    }
    r.arrange(paged: true, joinStrips: true);
    await idle();
    List<int> near(int n) => [for (final (_, p) in r.near(n)) p];
    expect(near(3), [4, 5, 6, 7, 8, 9, 2, 3]);
    r.show(r.at - 1);
    expect(r.page, 2);
    expect(near(3), [2, 3, 0, 1, 4, 5], reason: 'there is one turn before it');
    r.show(r.at + 1);
    expect(near(1), [4, 5, 6, 7, 2, 3]);
    r
      ..turnTo(10)
      ..turnTo(0);
    expect(near(3), [0, 1, 2, 3, 4, 5], reason: 'a jump to the start is read on from');
    expect(near(0), isEmpty);
  });
}
