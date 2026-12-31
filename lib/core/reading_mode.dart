import 'models.dart';
import 'settings.dart';

/// What a series keeps of its own, apart from the setting that holds the default.
enum SeriesChoice {
  mode('seriesModes', 'reader.mode'),
  fit('seriesFits', 'reader.fit'),
  pages('seriesPages', 'reader.double'),
  cover('seriesCovers', 'reader.coverAlone', {'alone', 'paired'}),
  trim('seriesTrims', 'reader.trim', {'on', 'off'}),
  tone('seriesTones', 'reader.tone'),
  download('seriesDownloads', 'dl.ahead', {'always', 'never'});

  const SeriesChoice(this.store, this.option, [this._values]);
  final String store, option;

  /// For an option without choices of its own.
  final Set<String>? _values;

  static final _known = {for (final c in values) c: c._values ?? options.firstWhere((o) => o.key == c.option).choices.keys.toSet()};
  bool knows(Object? v) => _known[this]!.contains(v);
}

/// Strip pages are far taller than wide; manga pages about 1.4.
const tallPage = 1.8;

/// Which mode a title opens in: the one picked in the reader for that series, else Reading mode
/// for manhwa when its kind or format has a word from Read as manhwa or its pages are [tallPage]
/// tall (sources call strips "OEL", "Comic" or "Manga" too), else Reading mode for manga when it
/// has one from Read as manga, else Reading mode.
extension ReadingModes on Settings {
  bool readsAsStrip(Gallery g) => _hasKind(g, 'reader.stripKinds');

  bool _hasKind(Gallery g, String key) {
    final words = [for (final w in s(key).toLowerCase().split(RegExp(r'\s*[,;]\s*'))) if (w.trim().isNotEmpty) w.trim()];
    final kinds = [g.category, ...g.tagsIn('type'), ...g.tagsIn('format')].map((k) => k.toLowerCase());
    return kinds.any((k) => words.any(k.contains));
  }

  /// What was picked in the reader for [seriesKey]'s series, if anything.
  String? seriesChoice(SeriesChoice c, String seriesKey) => switch (raw(c.store)) {
        final Map all when c.knows(all[seriesKey]) => all[seriesKey] as String,
        _ => null,
      };

  void setSeriesChoices(SeriesChoice c, Map<String, String?> picked) {
    if (picked.isEmpty) return;
    final all = {if (raw(c.store) case final Map had) ...had.cast<String, dynamic>()};
    for (final MapEntry(:key, :value) in picked.entries) {
      value == null ? all.remove(key) : all[key] = value;
    }
    set(c.store, all.isEmpty ? null : all);
  }

  /// Picked in the reader: a series keeps it, a single gallery changes the default in [option],
  /// unless it has a choice of its own (from its file).
  /// Picking the default forgets the series' own.
  void _pick(SeriesChoice c, Gallery g, String option, String v) {
    if (!g.isSeries && g.chapter.isEmpty && seriesChoice(c, g.seriesKey) == null) return set(option, v);
    setSeriesChoices(c, {g.seriesKey: v == s(option) ? null : v});
  }

  String? ownMode(Gallery g) => seriesChoice(SeriesChoice.mode, g.seriesKey);

  /// The setting that holds [g]'s default; [tall] says what its pages look like.
  String modeKey(Gallery g, {bool? tall}) => tall == true || readsAsStrip(g)
      ? 'reader.modeStrip'
      : _hasKind(g, 'reader.mangaKinds')
          ? 'reader.modeManga'
          : 'reader.mode';

  String modeFor(Gallery g, {bool? tall}) => ownMode(g) ?? s(modeKey(g, tall: tall));

  void pickMode(Gallery g, String mode, {bool? tall}) => _pick(SeriesChoice.mode, g, modeKey(g, tall: tall), mode);

  /// Page fit for [g].
  String fitFor(Gallery g) => seriesChoice(SeriesChoice.fit, g.seriesKey) ?? s('reader.fit');
  void pickFit(Gallery g, String fit) => _pick(SeriesChoice.fit, g, 'reader.fit', fit);

  /// When [g] shows two pages side by side.
  String pagesFor(Gallery g) => seriesChoice(SeriesChoice.pages, g.seriesKey) ?? s('reader.double');
  void pickPages(Gallery g, String pages) => _pick(SeriesChoice.pages, g, 'reader.double', pages);

  /// Whether [g]'s first page stands alone with two pages on.
  bool coverAloneFor(Gallery g) => switch (seriesChoice(SeriesChoice.cover, g.seriesKey)) {
        final own? => own == 'alone',
        null => b('reader.coverAlone'),
      };

  /// Always the title's own, a single gallery's too: it says how this one was scanned.
  void pickCoverAlone(Gallery g, bool alone) =>
      setSeriesChoices(SeriesChoice.cover, {g.seriesKey: alone == b('reader.coverAlone') ? null : alone ? 'alone' : 'paired'});

  /// Whether the empty borders of [g]'s pages are left out. As [toneFor], always the title's own:
  /// it says how this one was scanned or colored.
  bool trimFor(Gallery g) => switch (seriesChoice(SeriesChoice.trim, g.seriesKey)) {
        final own? => own == 'on',
        null => b('reader.trim'),
      };
  void pickTrim(Gallery g, bool on) => setSeriesChoices(SeriesChoice.trim, {g.seriesKey: on == b('reader.trim') ? null : on ? 'on' : 'off'});

  /// Whether Hon downloads [seriesKey]'s chapters by itself: `always`, `never`, or null as the
  /// settings and its categories say.
  String? downloadsFor(String seriesKey) => seriesChoice(SeriesChoice.download, seriesKey);
  void pickDownloads(String seriesKey, String? v) => setSeriesChoices(SeriesChoice.download, {seriesKey: v});

  /// The colors [g]'s pages are drawn in.
  String toneFor(Gallery g) => seriesChoice(SeriesChoice.tone, g.seriesKey) ?? s('reader.tone');
  void pickTone(Gallery g, String tone) => setSeriesChoices(SeriesChoice.tone, {g.seriesKey: tone == s('reader.tone') ? null : tone});
}
