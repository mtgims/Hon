import 'models.dart';
import 'settings.dart';

const _known = {'ltr', 'rtl', 'vertical', 'webtoon'};

/// Strip pages are far taller than wide; manga pages about 1.4.
const tallPage = 1.8;

/// Which mode a title opens in: the one picked in the reader for that series, else Reading mode
/// for manhwa when its kind or format has a word from Read as manhwa or its pages are [tallPage]
/// tall (sources call strips "OEL", "Comic" or "Manga" too), else Reading mode for manga when it
/// has one from Read as manga, else Reading mode.
extension ReadingModes on Settings {
  Map get _modes => raw('seriesModes') is Map ? raw('seriesModes') as Map : const {};

  bool readsAsStrip(Gallery g) => _hasKind(g, 'reader.stripKinds');

  bool _hasKind(Gallery g, String key) {
    final words = [for (final w in s(key).toLowerCase().split(RegExp(r'\s*[,;]\s*'))) if (w.trim().isNotEmpty) w.trim()];
    final kinds = [g.category, ...g.tagsIn('type'), ...g.tagsIn('format')].map((k) => k.toLowerCase());
    return kinds.any((k) => words.any(k.contains));
  }

  /// The mode picked in the reader for [g]'s series, if any.
  String? ownMode(Gallery g) {
    final own = _modes[g.seriesKey];
    return own is String && _known.contains(own) ? own : null;
  }

  /// The setting that holds [g]'s default; [tall] says what its pages look like.
  String modeKey(Gallery g, {bool? tall}) => tall == true || readsAsStrip(g)
      ? 'reader.modeStrip'
      : _hasKind(g, 'reader.mangaKinds')
          ? 'reader.modeManga'
          : 'reader.mode';

  String modeFor(Gallery g, {bool? tall}) => ownMode(g) ?? s(modeKey(g, tall: tall));

  /// Picked in the reader: a series keeps it, a single gallery changes the default for its kind,
  /// unless it has a mode of its own (from its file).
  /// Picking the default forgets the series' own.
  void pickMode(Gallery g, String mode, {bool? tall}) {
    if (!g.isSeries && g.chapter.isEmpty && ownMode(g) == null) return set(modeKey(g, tall: tall), mode);
    setSeriesMode(g.seriesKey, mode == s(modeKey(g, tall: tall)) ? null : mode);
  }

  /// What the reader keeps for [seriesKey]'s series, if anything.
  String? seriesMode(String seriesKey) => _modes[seriesKey] is String ? _modes[seriesKey] as String : null;

  void setSeriesMode(String seriesKey, String? mode) => setSeriesModes({seriesKey: mode});

  void setSeriesModes(Map<String, String?> modes) {
    if (modes.isEmpty) return;
    final all = Map<String, dynamic>.from(_modes);
    for (final MapEntry(:key, :value) in modes.entries) {
      value == null ? all.remove(key) : all[key] = value;
    }
    set('seriesModes', all.isEmpty ? null : all);
  }
}
