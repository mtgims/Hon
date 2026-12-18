import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'blacklist.dart';
import 'chapter_filter.dart';
import 'history.dart';
import 'library.dart';
import 'query.dart';
import 'settings.dart';
import 'shelf.dart';
import 'summaries.dart';
import 'telemetry.dart';

/// A title as a library row. Its unread count is worked out when a card shows it, unless the
/// category filters or sorts by it.
class LibraryRow {
  final LibraryTitle title;
  final LibraryRows _rows;
  const LibraryRow(this.title, this._rows);
  int? get unread => _rows.unreadOf(title);
}

/// What each library category lists, in its order and through its filters.
class LibraryRows {
  final Shelf shelf;
  final Library library;
  final History history;
  final Summaries summaries;
  final Settings settings;
  final Map<String, Source> sources;
  LibraryRows(this.shelf, this.library, this.history, this.summaries, this.settings, this.sources);

  /// How often a category's rows and the options sheet's languages were worked out.
  @visibleForTesting
  int rowsWorkedOut = 0, languagesWorkedOut = 0;

  /// How often a title's unread chapters were counted (telemetry reports it with the rows), here
  /// or as a [Summaries] row.
  int get unreadCounted => _counted + summaries.worked;
  int _counted = 0;

  /// Downloads › Saved lists the disk, everything else the library.
  List<LibraryTitle> titlesFor(ShelfCategory c) => c.id == Shelf.savedId ? savedTitles(shelf, library) : libraryTitles(shelf, library);

  // Counting a long series' unread chapters walks all of them, for every title of every category.
  final _unread = Expando<(Object, int?)>();

  /// A series in the library goes by its [Summaries] row; anything else is counted here, kept
  /// until that series' reading, the downloads or the settings change.
  int? unreadOf(LibraryTitle t) {
    if (t.entry != null && t.gallery.isSeries) return summaries.of(t)?.unread;
    final g = t.gallery, stamp = (history.versionOf(g.seriesKey), settings.versionOf(Settings.chapterPart), t.item);
    if (_unread[g] case (final at, final n) when at == stamp) return n;
    _counted++;
    final n = unreadIn(t, finished: history.finishedIn(g.seriesKey), filter: settings.chapterFilterFor(t.key));
    _unread[g] = (stamp, n);
    return n;
  }

  /// What [c]'s rows depend on: they're worked out again when it changes. Reading counts only
  /// for a category that sorts or filters by it.
  Object keyOf(ShelfCategory c) {
    final byReading = c.sort == 'read' || c.sort == 'unread' || c.filter['unread'] == true;
    final language = c.filter['language'] != null;
    return (c, shelf.versionOf(c.id), shelf.generation, library.generation, byReading ? history.generation : null,
        byReading ? summaries.generation : language ? summaries.languagesVersion : null, settings.generation);
  }

  /// [c]'s rows for the text filter [query], in its order.
  List<LibraryRow> rows(ShelfCategory c, String query) {
    rowsWorkedOut++;
    final f = c.filter;
    final rows = <LibraryRow>[];
    final saved = c.id == Shelf.savedId;
    for (final t in titlesFor(c)) {
      if (c.id != Shelf.allId && !saved && !t.categories.contains(c.id)) continue;
      final g = t.gallery;
      if (!matchesLocal(g, query) || settings.verdict(g, 'library').action == BlAction.hide) continue;
      if (!saved && (f['downloaded'] == 'yes' && !t.downloaded || f['downloaded'] == 'no' && t.downloaded)) continue;
      if (saved && (f['library'] == 'yes' && t.entry == null || f['library'] == 'no' && t.entry != null)) continue;
      if (f['source'] case final String src when g.source != src) continue;
      if (f['language'] case final String l when !_languages(t).contains(l)) continue;
      if (f['unread'] == true && unreadOf(t) == 0) continue;
      rows.add(LibraryRow(t, this));
    }
    return Telemetry.time('rows.sort', () => _sorted(c, rows), () => {'sort': c.sort, 'n': rows.length});
  }

  List<LibraryRow> _sorted(ShelfCategory c, List<LibraryRow> rows) {
    final never = DateTime(0);
    Comparable<Object> key(LibraryRow r) {
      final g = r.title.gallery;
      return switch (c.sort) {
        'title' => lowTitle(g),
        'artist' => g.tagsIn('artist').join().toLowerCase(),
        // By source, then by title.
        'source' => '${(sources[g.source]?.name ?? g.source).toLowerCase()}\u0000${lowTitle(g)}',
        'read' => history.lastReadIn(r.title.key) ?? never,
        'unread' => r.unread ?? 0,
        _ => r.title.added,
      };
    }

    // Each row's key worked out once, not in every comparison; ties keep the rows' order.
    final keys = [for (final r in rows) key(r)];
    final az = const {'title', 'artist', 'source'}.contains(c.sort);
    final order = List.generate(rows.length, (i) => i)
      ..sort((a, b) => switch (az ? keys[a].compareTo(keys[b]) : keys[b].compareTo(keys[a])) { 0 => a - b, final x => x });
    return [for (final i in order) rows[i]];
  }

  Set<String> _languages(LibraryTitle t) {
    final g = t.gallery;
    return {
      for (final l in g.language.split(', ')) if (l.isNotEmpty) l.toLowerCase(),
      for (final c in g.chapters) if (c.language.isNotEmpty) c.language.toLowerCase(),
      if (t.entry != null && g.isSeries) ...?summaries.of(t)?.languages,
    };
  }

  // The options sheet is built again on every pick, and listing languages goes through every
  // chapter of every title: kept until the titles or the downloads change.
  (Object, List<String>)? _languageList;

  /// The languages [titles] of [c] come in, for its filter.
  List<String> languagesIn(ShelfCategory c, List<LibraryTitle> titles) {
    final key = (shelf.generation, library.generation, summaries.languagesVersion, c.id == Shelf.savedId);
    if (_languageList case (final at, final list) when at == key) return list;
    languagesWorkedOut++;
    final list = {for (final t in titles) ..._languages(t)}.toList()..sort();
    _languageList = (key, list);
    return list;
  }
}
