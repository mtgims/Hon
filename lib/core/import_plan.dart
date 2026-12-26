import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'l10n.dart';
import 'library.dart';
import 'local_pages.dart';
import 'local_works.dart';
import 'models.dart';
import 'shelf.dart';

/// What the user picked. [skipped]: names of files a phone's picker left out.
typedef Picked = ({List<String> paths, List<String> skipped});

/// A found title as it will be imported.
class PlannedWork {
  final LocalWork work;
  String title;

  /// Unticked ones are left out.
  bool on = true;

  /// The key of the library's series its chapters join, instead of making a new one. The series
  /// itself is looked up when they're written: it may have moved or got chapters by then.
  String? into;

  /// Already in the library folder: its files stay where they are.
  final bool inPlace;

  /// How many of its chapters, or itself, the library has.
  int there = 0;

  /// The key of the title whose files are all in the library's folder while the library doesn't have
  /// it: taken out of it, or a crash came before it went in. Importing puts it in, copying nothing.
  String? left;

  PlannedWork(this.work, {required this.inPlace}) : title = work.title;

  int get count => work.parts.length;
  bool get nothingNew => there >= count && left == null;

  /// What importing it copies.
  int get bytes => inPlace || left != null ? 0 : work.bytes;

  /// Its chapters that [series] doesn't have.
  List<(LocalPart, Chapter)> missingFrom(LibraryItem? series) {
    final have = {for (final c in series?.chapters ?? const <LibraryItem>[]) c.gallery.chapter.toLowerCase()};
    return [for (final (i, c) in work.chapters.indexed) if (!have.contains(c.id.toLowerCase())) (work.parts[i], c)];
  }
}

/// What an import will do, for the user to look over and change first.
class ImportPlan extends ChangeNotifier {
  final Library _library;
  final Shelf _shelf;

  /// The library's folder when the titles were looked for.
  final String root;
  final Picked picked;
  final works = <PlannedWork>[];
  final List<({String name, String why})> refused;

  /// The library categories its titles go in.
  List<String> categories = [];

  ImportPlan(this._library, this._shelf, this.picked, FoundWorks found, {required this.root})
      : refused = [...found.refused, for (final n in picked.skipped) (name: n, why: tr('{format} files aren\'t supported', {'format': p.extension(n).replaceFirst('.', '').toUpperCase()}))] {
    for (final w in found.works) {
      final inside = w.parts.every((x) => x.inside);
      // In the library folder a series is a folder of chapters. Anything else there is left as
      // the titles it already is.
      if (inside && w.series && !_laidOut(w)) {
        works.addAll([for (final x in w.parts) _plan(LocalWork.single(x), inPlace: true)]);
      } else {
        works.add(_plan(w, inPlace: inside));
      }
    }
  }

  static bool _laidOut(LocalWork w) => w.folder != null && w.parts.every((x) => p.equals(p.dirname(x.path), w.folder!));

  PlannedWork _plan(LocalWork w, {required bool inPlace}) {
    final x = PlannedWork(w, inPlace: inPlace);
    if (w.series && !inPlace) {
      x.into = switch (w.hon?.seriesKey) {
        final own? => (_library.byKey[own]?.isSeries ?? false) ? own : null,
        null => _mine.series[_fold(w.title)],
      };
    }
    _look(x);
    x.on = !x.nothingNew;
    return x;
  }

  static String _fold(String title) => title.trim().toLowerCase();

  // The library's titles by what a found one is compared with, once per change: an import can find
  // thousands in a library of thousands.
  Object? _mineAt;
  late ({Map<String, String> series, Map<(String, int), String> titles, Set<String> places}) _known;
  ({Map<String, String> series, Map<(String, int), String> titles, Set<String> places}) get _mine {
    final at = (_library.items, _library.items.length, _library.generation);
    if (_mineAt != at) {
      _mineAt = at;
      final series = <String, String>{}, titles = <(String, int), String>{};
      for (final i in _library.items) {
        if (i.gallery.source != 'local') continue;
        i.isSeries ? series.putIfAbsent(_fold(i.gallery.title), () => i.gallery.key) : titles.putIfAbsent((_fold(i.gallery.title), i.gallery.pages), () => i.gallery.key);
      }
      _known = (series: series, titles: titles, places: {for (final i in _library.items) if (_shelf.contains(i.gallery)) p.normalize(i.path)});
    }
    return _known;
  }

  void _look(PlannedWork x) {
    final w = x.work, part = w.parts.first;
    x.left = null;
    if (x.inPlace) {
      x.there = _mine.places.contains(p.normalize(w.series ? w.folder! : part.path)) ? x.count : 0;
      return;
    }
    final has = w.series ? seriesOf(x) : _library.byKey[part.hon?.key ?? _mine.titles[(_fold(x.title), part.pages)]];
    x.there = w.series ? x.count - x.missingFrom(has).length : has == null ? 0 : 1;
    if (has != null && x.there >= x.count && !_shelf.contains(has.gallery)) x.left = has.gallery.key;
  }

  /// The library's series [w] goes in, if it's to join one.
  LibraryItem? seriesOf(PlannedWork w) => w.into == null ? null : _library.byKey[w.into];

  Iterable<PlannedWork> get chosen => works.where((w) => w.on && (w.title.trim().isNotEmpty));

  void toggle(PlannedWork w) => _change(() => w.on = !w.on);

  void rename(PlannedWork w, String title) => _change(() {
        w.title = title.trim();
        _look(w);
      });

  /// Whether [w]'s chapters can go to a series the library has.
  bool joinsSeries(PlannedWork w) => w.work.series && !w.inPlace && w.work.hon == null && _mine.series.isNotEmpty;

  /// The local series [w]'s chapters can go to.
  List<LibraryItem> seriesFor(PlannedWork w) => !joinsSeries(w)
      ? const []
      : ([for (final i in _library.items) if (i.isSeries && i.gallery.source == 'local') i]
        ..sort((a, b) => naturalCompare(a.gallery.title, b.gallery.title)));

  void putInto(PlannedWork w, LibraryItem? series) => _change(() {
        w.into = series?.gallery.key;
        _look(w);
        w.on = !w.nothingNew;
      });

  /// A series that is really several titles.
  void split(PlannedWork w) => _change(() {
        final i = works.indexOf(w);
        works
          ..removeAt(i)
          ..insertAll(i, [for (final x in w.work.parts) _plan(LocalWork.single(x), inPlace: w.inPlace)]);
      });

  /// Titles that can become one series: not Hon's own downloads, nor in the library folder.
  static bool joins(PlannedWork w) => !w.inPlace && w.work.hon == null && w.work.parts.every((x) => x.hon == null && x.images.isEmpty);

  void join(List<PlannedWork> list, String title) => _change(() {
        final i = works.indexOf(list.first), gone = list.toSet();
        works.removeWhere(gone.contains);
        works.insert(min(i, works.length), _plan(LocalWork.ofSeries(title.trim(), [for (final w in list) ...w.work.parts]), inPlace: false));
      });

  void put(List<String> ids) => _change(() => categories = ids);

  void _change(void Function() f) {
    f();
    notifyListeners();
  }
}
