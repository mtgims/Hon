import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';

import 'blacklist.dart';
import 'catalogue.dart';
import 'models.dart';
import 'query.dart';
import 'store.dart';
import 'update_manifest.dart' show defaultUpdateUrl;
import 'user_agents.dart';
import 'change.dart';
import 'list_edit.dart';
import 'l10n.dart' show languages, tr;

enum SType { toggle, slider, choice, text, color }

/// The settings screen is generated from these, so every entry is searchable, resettable and
/// exportable.
class Opt {
  final String key, group, title, help;
  final SType type;
  final Object def;
  final double min, max;
  final int divisions;
  final Map<String, String> choices;

  /// Choices are added at run time (installed sources), so any value is kept.
  final bool open;

  /// `desktop`, `touch` or both (empty). Category pages only list what applies; search finds
  /// everything.
  final String ui;

  /// Shown first on its page, for what most people set; the page's others wait under "More
  /// options". A page with none of these shows all it has.
  final bool main;
  const Opt(this.key, this.group, this.title, this.type, this.def,
      {this.help = '', this.min = 0, this.max = 1, this.divisions = 0, this.choices = const {}, this.ui = '', this.open = false, this.main = false});
}

/// What the screen shows, in the user's language; the fields stay English (search finds both).
extension OptText on Opt {
  String get label => tr(title);
  String get hint => help.isEmpty ? '' : tr(help);
  // Languages keep their own names.
  Map<String, String> get choiceLabels => {for (final e in choices.entries) e.key: languages.containsKey(e.key) ? e.value : tr(e.value)};
}

const tapChoices = {
  'prev': 'Previous page', 'next': 'Next page', 'menu': 'Toggle menu', 'none': 'Nothing',
};

const options = <Opt>[
  Opt('ui.language', 'Appearance', 'Language', SType.choice, 'system', main: true, choices: {'system': 'Follow system', ...languages}),
  Opt('theme.mode', 'Appearance', 'Theme', SType.choice, 'system', main: true,
      choices: {'system': 'Follow system', 'light': 'Light', 'dark': 'Dark'}),
  Opt('theme.seed', 'Appearance', 'Accent color', SType.color, 0xFFE0436B, main: true),
  Opt('theme.variant', 'Appearance', 'Color style', SType.choice, 'tonalSpot', choices: {
    'tonalSpot': 'Balanced', 'vibrant': 'Vibrant', 'expressive': 'Expressive',
    'neutral': 'Neutral', 'monochrome': 'Monochrome', 'fidelity': 'Exact accent',
  }),
  Opt('theme.black', 'Appearance', 'Pure black background', SType.toggle, false, main: true),
  Opt('theme.textScale', 'Appearance', 'Text size', SType.slider, 1.0, main: true, min: .7, max: 1.8, divisions: 22),
  Opt('theme.uiScale', 'Appearance', 'App size', SType.slider, 1.0, main: true, min: .7, max: 1.5, divisions: 16),
  Opt('theme.density', 'Appearance', 'Compact controls', SType.toggle, false),
  Opt('theme.surface', 'Appearance', 'Backgrounds', SType.choice, 'neutral',
      choices: {'neutral': 'Neutral gray', 'tinted': 'Tinted with accent'}),
  Opt('theme.borders', 'Appearance', 'Outline panels and cards', SType.toggle, true),
  Opt('theme.font', 'Appearance', 'Font', SType.text, '', help: 'Empty: system font'),
  Opt('ui.layout', 'Appearance', 'Interface', SType.choice, 'auto',
      choices: {'auto': 'Automatic', 'desktop': 'Desktop', 'touch': 'Touch'}),
  Opt('ui.style', 'Appearance', 'Style', SType.choice, 'auto', main: true, ui: 'touch',
      choices: {'auto': 'Automatic', 'ios': 'iOS', 'material': 'Android'}),
  Opt('ui.renderer', 'Appearance', 'Linux display mode', SType.choice, 'auto',
      choices: {'auto': 'Automatic', 'wayland': 'Wayland', 'x11': 'X11 / XWayland', 'software': 'Software (no GPU)'},
      help: 'Takes effect on next start'),
  Opt('side.mode', 'Appearance', 'Sidebar', SType.choice, 'auto',
      choices: {'auto': 'Collapse when narrow', 'full': 'Always full', 'icons': 'Icons only'}, ui: 'desktop'),
  Opt('side.width', 'Appearance', 'Sidebar width', SType.slider, 224.0, min: 170, max: 360, divisions: 19, ui: 'desktop'),
  Opt('side.groups', 'Appearance', 'Sidebar group headings', SType.toggle, true),
  Opt('side.feeds', 'Appearance', 'Show feeds in the sidebar', SType.toggle, true, ui: 'desktop'),
  Opt('side.saved', 'Appearance', 'Show saved searches in the sidebar', SType.toggle, true),
  Opt('side.categories', 'Appearance', 'Show library categories in the sidebar', SType.toggle, true, ui: 'desktop'),
  Opt('side.badges', 'Appearance', 'Show counts in the sidebar', SType.toggle, true),
  Opt('theme.motion', 'Appearance', 'Animations', SType.choice, 'system', choices: {'system': 'Follow system', 'on': 'On|animations', 'off': 'Off|animations'}),
  Opt('theme.scrollbars', 'Appearance', 'Scrollbars', SType.choice, 'off',
      choices: {'off': 'Hidden', 'scrolling': 'While scrolling', 'always': 'Always'}, ui: 'desktop'),
  Opt('ui.wheel', 'Appearance', 'Mouse wheel speed', SType.choice, 'normal',
      choices: {'system': 'Follow system', 'normal': 'Normal', 'fast': 'Fast'}, ui: 'desktop'),
  Opt('theme.predictiveBack', 'Appearance', 'Shrink the page when swiping back', SType.toggle, false, ui: 'touch'),
  Opt('ui.haptics', 'Appearance', 'Vibrate on long-press', SType.toggle, true, ui: 'touch'),
  Opt('ui.hideBars', 'Appearance', 'Hide bars while scrolling', SType.toggle, true, ui: 'touch'),
  Opt('ui.fabFold', 'Appearance', 'Fold button labels while scrolling', SType.toggle, true, ui: 'touch'),
  Opt('ui.tapOutside', 'Appearance', 'Tap outside a text box to close the keyboard', SType.toggle, true, ui: 'touch'),
  Opt('ui.columns', 'Appearance', 'Two columns on wide screens', SType.toggle, true, ui: 'touch'),
  Opt('nav.style', 'Appearance', 'Navigation placement', SType.choice, 'auto', ui: 'touch',
      choices: {'auto': 'Automatic', 'bottom': 'Bottom bar', 'rail': 'Side rail', 'top': 'Tab bar at the top', 'sidebar': 'Sidebar'}),
  Opt('nav.frosted', 'Appearance', 'Frosted bars', SType.toggle, true, ui: 'touch'),
  Opt('nav.accent', 'Appearance', 'Accent color on the bottom bar', SType.toggle, false, ui: 'touch'),
  Opt('nav.labels', 'Appearance', 'Show navigation labels', SType.toggle, true, ui: 'touch'),
  Opt('nav.badges', 'Appearance', 'Show download and new chapter counts', SType.toggle, true, ui: 'touch'),
  Opt('nav.search', 'Appearance', 'Search bar on Browse', SType.toggle, true),
  Opt('nav.back', 'Appearance', 'Back button in a section', SType.choice, 'first', ui: 'touch',
      choices: {'first': 'Go to the first section', 'previous': 'Go to the previous section', 'exit': 'Leave the app'}),
  Opt('grid.layout', 'Cover grid', 'Layout', SType.choice, 'overlay', main: true, choices: {
    'cover': 'Cover + title', 'overlay': 'Title over cover', 'bare': 'Cover only', 'list': 'Detailed list',
  }),
  // 0: what fits the screen (coverWidth).
  Opt('grid.width', 'Cover grid', 'Cover width', SType.slider, 0.0, main: true, min: 90, max: 420, divisions: 33),
  Opt('grid.aspect', 'Cover grid', 'Cover shape (width ÷ height)', SType.slider, .7, min: .5, max: 1.5, divisions: 20),
  Opt('grid.gap', 'Cover grid', 'Spacing', SType.slider, 8.0, min: 0, max: 32, divisions: 32),
  Opt('grid.radius', 'Cover grid', 'Corner radius', SType.slider, 10.0, min: 0, max: 32, divisions: 32),
  Opt('grid.fit', 'Cover grid', 'Cover fit', SType.choice, 'cover',
      choices: {'cover': 'Fill (crop)', 'contain': 'Fit whole cover'}),
  Opt('grid.titleLines', 'Cover grid', 'Title lines', SType.slider, 2.0, main: true, min: 1, max: 5, divisions: 4),
  Opt('grid.titleLang', 'Cover grid', 'Title language', SType.choice, 'main',
      choices: {'main': 'English / romanized', 'alt': 'Japanese when available'}),
  Opt('grid.hover', 'Cover grid', 'Quick buttons on mouse hover', SType.toggle, true, ui: 'desktop'),
  Opt('grid.longPress', 'Cover grid', 'Long-press on a cover', SType.choice, 'menu', ui: 'touch',
      choices: {'menu': 'Show actions', 'select': 'Select several', 'read': 'Read', 'download': 'Download', 'none': 'Nothing'}),
  Opt('grid.badgePages', 'Cover grid', 'Show page count', SType.toggle, true),
  Opt('grid.language', 'Cover grid', 'Show language', SType.choice, 'differs',
      choices: {'differs': 'Only another than most of the library', 'always': 'Always', 'never': 'Never'}),
  Opt('grid.badgeSource', 'Cover grid', 'Show source', SType.toggle, false),
  Opt('grid.badgeRating', 'Cover grid', 'Show rating / favorites', SType.toggle, false),
  Opt('grid.badgeUnread', 'Cover grid', 'Show unread chapters in the library', SType.toggle, true, main: true),
  Opt('grid.badgeDone', 'Cover grid', 'Show chapter count and language on read series', SType.toggle, false),
  Opt('grid.badgeLibrary', 'Cover grid', 'Mark titles in your library', SType.toggle, true, main: true),
  Opt('grid.saved', 'Cover grid', 'Mark downloaded titles', SType.choice, 'outside',
      choices: {'outside': 'Not in Library', 'always': 'Always', 'never': 'Never'}),
  Opt('grid.hideSaved', 'Cover grid', 'Hide already downloaded while browsing', SType.toggle, false, main: true),
  Opt('detail.cover', 'Title page', 'Cover', SType.choice, 'large', main: true, ui: 'touch',
      choices: {'large': 'Large, behind the title', 'side': 'Beside the title', 'none': 'Hidden'}),
  Opt('detail.largePicture', 'Title page', 'Large cover pictures', SType.choice, 'sharpest',
      choices: {'sharpest': 'Source or MangaBaka', 'source': 'Only the source'}),
  Opt('detail.coverColors', 'Title page', 'Colors from the cover', SType.toggle, true, main: true),
  Opt('detail.bar', 'Title page', 'Keep the buttons at the bottom', SType.toggle, true, ui: 'touch'),
  Opt('fav.askFolder', 'Title page', 'Ask which favorites folder', SType.toggle, true),
  Opt('detail.chapterOrder', 'Title page', 'Chapters', SType.choice, 'newest', main: true,
      choices: {'newest': 'Newest first', 'oldest': 'Oldest first'}),
  Opt('chapters.languages', 'Title page', 'Chapter languages', SType.text, '', main: true,
      help: 'Codes like en, es, pt-br. Empty: all'),
  Opt('chapters.onePerNumber', 'Title page', 'One copy of each chapter', SType.toggle, true, main: true),
  Opt('chapters.gaps', 'Title page', 'Show missing chapter numbers', SType.toggle, true),
  Opt('chapters.browse', 'Title page', 'Browse long chapter lists quickly', SType.toggle, true),
  Opt('detail.chapterLongPress', 'Title page', 'Long-press on a chapter', SType.choice, 'menu', ui: 'touch',
      choices: {'menu': 'Show actions', 'select': 'Select several'}),
  Opt('detail.tagTap', 'Title page', 'Tapping a tag', SType.choice, 'search',
      choices: {'search': 'Searches it', 'menu': 'Shows its actions'}),
  Opt('detail.titleLines', 'Title page', 'Title lines', SType.slider, 3.0, min: 1, max: 10, divisions: 9),
  Opt('detail.tagRows', 'Title page', 'Rows of tags shown', SType.slider, 2.0, min: 1, max: 10, divisions: 9),
  Opt('detail.aboutLength', 'Title page', 'Description length', SType.slider, 300.0, min: 100, max: 1000, divisions: 18),
  Opt('detail.tagLabels', 'Title page', 'Tag group names', SType.choice, 'above', ui: 'touch',
      choices: {'above': 'Above the tags', 'side': 'Beside the tags'}),
  Opt('reader.mode', 'Reader', 'Reading mode', SType.choice, 'ltr', main: true, choices: {
    'ltr': 'Left to right', 'rtl': 'Right to left', 'vertical': 'Vertical pages', 'webtoon': 'Continuous scroll',
  }),
  Opt('reader.modeManga', 'Reader', 'Reading mode for manga', SType.choice, 'rtl', main: true, choices: {
    'ltr': 'Left to right', 'rtl': 'Right to left', 'vertical': 'Vertical pages', 'webtoon': 'Continuous scroll',
  }),
  Opt('reader.modeStrip', 'Reader', 'Reading mode for manhwa', SType.choice, 'webtoon', main: true, choices: {
    'ltr': 'Left to right', 'rtl': 'Right to left', 'vertical': 'Vertical pages', 'webtoon': 'Continuous scroll',
  }),
  Opt('reader.mangaKinds', 'Reader', 'Read as manga', SType.text, 'manga, doujinshi'),
  Opt('reader.stripKinds', 'Reader', 'Read as manhwa', SType.text, 'manhwa, manhua, webtoon, webcomic, long strip'),
  Opt('reader.double', 'Reader', 'Two pages side by side', SType.choice, 'tablet', main: true,
      choices: {'never': 'Never', 'tablet': 'Tablets in landscape', 'landscape': 'In landscape', 'always': 'Always'}),
  Opt('reader.coverAlone', 'Reader', 'First page alone in two-page mode', SType.toggle, true),
  Opt('reader.joinStrips', 'Reader', 'Join thin strips to the page before', SType.toggle, true),
  Opt('reader.fit', 'Reader', 'Page fit', SType.choice, 'contain', main: true, choices: {
    'contain': 'Whole page', 'width': 'Fit width', 'height': 'Fit height', 'none': 'Original size',
  }),
  Opt('reader.trim', 'Reader', 'Trim empty borders', SType.toggle, false),
  Opt('reader.tone', 'Reader', 'Page colors', SType.choice, 'original', choices: {'original': 'Original', 'gray': 'Gray', 'inverted': 'Inverted'}),
  Opt('reader.dim', 'Reader', 'Dim pages, %', SType.slider, 0.0, min: 0, max: 80, divisions: 16),
  Opt('reader.warm', 'Reader', 'Warm colors, %', SType.slider, 0.0, min: 0, max: 100, divisions: 20),
  Opt('reader.background', 'Reader', 'Background', SType.color, 0xFF000000, main: true),
  Opt('reader.gap', 'Reader', 'Gap between pages (continuous)', SType.slider, 0.0, min: 0, max: 64, divisions: 32),
  Opt('reader.maxWidth', 'Reader', 'Max page width, % (continuous)', SType.slider, 100.0, min: 20, max: 100, divisions: 16),
  Opt('reader.wideFull', 'Reader', 'Wide drawings use the full width (continuous)', SType.toggle, true),
  Opt('reader.preload', 'Reader', 'Pages to preload', SType.slider, 3.0, min: 0, max: 12, divisions: 12),
  Opt('reader.doubleTapZoom', 'Reader', 'Double-tap zoom level', SType.slider, 2.5, min: 1, max: 6, divisions: 20),
  Opt('reader.tapLeft', 'Reader', 'Tap left side', SType.choice, 'prev', choices: tapChoices),
  Opt('reader.tapCenter', 'Reader', 'Tap center', SType.choice, 'menu', choices: tapChoices),
  Opt('reader.tapRight', 'Reader', 'Tap right side', SType.choice, 'next', choices: tapChoices),
  Opt('reader.tapZone', 'Reader', 'Side tap zone size, %', SType.slider, 30.0, min: 5, max: 50, divisions: 9),
  Opt('reader.tapFlow', 'Reader', 'Side taps follow the reading direction', SType.toggle, true),
  Opt('reader.wholePage', 'Reader', 'See the whole page before turning it', SType.toggle, true),
  Opt('reader.stripSteady', 'Reader', 'Keep a zoomed strip from moving sideways', SType.toggle, true),
  Opt('reader.keepZoom', 'Reader', 'Keep the zoom on the next page', SType.toggle, true),
  Opt('reader.fullscreen', 'Reader', 'Hide system bars while reading', SType.toggle, true),
  Opt('reader.pageNumber', 'Reader', 'Always show page number', SType.toggle, false),
  Opt('reader.clock', 'Reader', 'Always show time and battery', SType.toggle, false),
  Opt('reader.resume', 'Reader', 'Resume where you left off', SType.toggle, true),
  Opt('reader.runOn', 'Reader', 'Read on into the next chapter', SType.toggle, true),
  Opt('reader.askNext', 'Reader', 'Look for new chapters at the end', SType.toggle, true),
  Opt('reader.accent', 'Reader', 'Bars in the color of the cover', SType.toggle, true),
  Opt('reader.glow', 'Reader', 'Colors from the pages between chapters', SType.toggle, true),
  Opt('reader.chaptersOpen', 'Reader', 'Keep the chapter list open', SType.toggle, false, ui: 'desktop'),
  Opt('reader.wheel', 'Reader', 'Mouse wheel', SType.choice, 'page', ui: 'desktop',
      choices: {'page': 'Turn pages', 'zoom': 'Zoom'}),
  Opt('reader.hoverMenu', 'Reader', 'Show bars when the mouse nears an edge', SType.toggle, true, ui: 'desktop'),
  Opt('reader.barsGo', 'Reader', 'Hide the bars when you read on', SType.toggle, true),
  Opt('reader.hidePointer', 'Reader', 'Hide the mouse pointer when it rests', SType.toggle, true, ui: 'desktop'),
  Opt('reader.skip', 'Reader', 'Pages skipped with Shift', SType.slider, 10.0, min: 2, max: 50, divisions: 48, ui: 'desktop'),
  Opt('reader.zoomButtons', 'Reader', 'Zoom buttons in the toolbar', SType.toggle, true, ui: 'desktop'),
  Opt('reader.fastTaps', 'Reader', 'Turn pages at once', SType.toggle, true, ui: 'touch'),
  Opt('reader.volumeKeys', 'Reader', 'Volume buttons', SType.choice, 'off', main: true, ui: 'touch',
      choices: {'off': 'Change the volume', 'down': 'Turn pages, down = next', 'up': 'Turn pages, up = next'}),
  Opt('reader.keepAwake', 'Reader', 'Keep the screen on', SType.toggle, true, main: true, ui: 'touch'),
  Opt('reader.orientation', 'Reader', 'Rotation', SType.choice, 'auto', main: true, ui: 'touch',
      choices: {'auto': 'Follow system', 'portrait': 'Portrait', 'landscape': 'Landscape'}),
  Opt('reader.autoSeconds', 'Reader', 'Auto-advance speed, seconds', SType.slider, 5.0, min: 1, max: 60, divisions: 59),
  Opt('reader.autoSmooth', 'Reader', 'Scroll smoothly in auto-advance', SType.toggle, true),
  Opt('catalogue.on', 'Browse', 'Catalogue', SType.toggle, true),
  Opt('catalogue.names', 'Browse', 'Titles in the catalogue', SType.choice, 'english', choices: {'english': 'English', 'original': 'Original'}),
  Opt('browse.panel', 'Browse', 'Show the picked title beside the covers', SType.toggle, true, main: true, ui: 'desktop'),
  Opt('browse.openOn', 'Browse', 'Browse opens on', SType.choice, 'catalogue',
      choices: {'catalogue': 'Catalogue', 'sources': 'Sources'}),
  Opt('browse.sort', 'Browse', 'Sort sources by', SType.choice, 'name',
      choices: {'name': 'Name', 'recent': 'Last opened', 'most': 'Most opened'}),
  Opt('browse.recent', 'Browse', 'Recently opened sources at the top', SType.slider, 3.0, min: 0, max: 10, divisions: 10),
  Opt('browse.feeds', 'Feeds', 'Where feeds go', SType.choice, 'section',
      choices: {'section': 'Their own section', 'tabs': 'Tabs in Browse'}),
  Opt('browse.sources', 'Feeds', 'Sources tab', SType.choice, 'first',
      choices: {'first': 'First', 'last': 'After my feeds', 'off': 'Hidden'}),
  Opt('dl.addToLibrary', 'Library', 'Downloading also adds to the library', SType.choice, 'never', main: true,
      choices: {'never': 'Never', 'ask': 'Offer it each time', 'always': 'Always'}),
  Opt('lib.askCategory', 'Library', 'Ask for categories when adding a title', SType.toggle, true, main: true),
  Opt('upd.every', 'Library', 'Check for new chapters', SType.choice, '24', main: true, choices: {
    'off': 'Only when I ask',
    'start': 'Every time Hon starts',
    '6': 'Every 6 hours',
    '24': 'Once a day',
    '168': 'Once a week',
  }),
  Opt('upd.notify', 'Library', 'Notify about new chapters', SType.toggle, false, main: true),
  Opt('upd.unread', 'Library', 'Updates shows unread chapters only', SType.toggle, false),
  Opt('upd.bySeries', 'Library', 'Updates shows one row per series', SType.toggle, true),
  Opt('upd.downloaded', 'Library', 'Check downloaded series too', SType.toggle, false),
  Opt('lib.count', 'Library', 'Show how many titles there are', SType.toggle, false),
  Opt('lib.tabCounts', 'Library', 'Show how many titles each tab holds', SType.toggle, false),
  Opt('lib.swipe', 'Library', 'Swipe between categories', SType.toggle, true, ui: 'touch'),
  Opt('lib.reading', 'Library', 'Books you’re reading', SType.choice, 'covers', main: true,
      choices: {'covers': 'Large covers', 'line': 'One line', 'off': 'Off'}),
  Opt('lib.behind', 'Library', 'Blurred cover behind the large covers', SType.toggle, true, ui: 'touch'),
  Opt('lib.settle', 'Library', 'Large covers open or close fully', SType.toggle, true, ui: 'touch'),
  Opt('lib.panel', 'Library', 'Show the picked title beside the library', SType.toggle, true, main: true, ui: 'desktop'),
  Opt('days.panel', 'Library', 'Show the picked title beside Updates and History', SType.toggle, true, ui: 'desktop'),
  Opt('lib.openOn', 'Library', 'Library opens on', SType.choice, 'last', main: true,
      choices: {'last': 'The category I left it on', 'all': 'All'}),
  Opt('search.source', 'Search', 'Default source', SType.choice, '', main: true, open: true,
      choices: {'': 'The one I searched last'}),
  Opt('search.panel', 'Search', 'Show the filter panel', SType.toggle, false, ui: 'desktop'),
  Opt('search.auto', 'Search', 'Apply filters as you change them', SType.toggle, true),
  Opt('search.panelWidth', 'Search', 'Filter panel width', SType.slider, 320.0, min: 260, max: 520, divisions: 26, ui: 'desktop'),
  Opt('search.suggest', 'Search', 'Tag suggestions while typing', SType.toggle, true, main: true,
      help: 'Sends what you type to the site'),
  Opt('search.history', 'Search', 'Remember recent searches', SType.toggle, true, main: true),
  Opt('versions.show', 'Search', 'Best version of titles found on several sources', SType.toggle, true, main: true),
  Opt('versions.byLanguage', 'Search', 'A row per language', SType.toggle, true),
  Opt('versions.rank', 'Search', 'Best version', SType.choice, 'complete',
      choices: {'complete': 'Most chapters', 'fresh': 'Newest', 'quality': 'Largest pages'}),
  Opt('versions.quality', 'Search', 'Compare page sizes', SType.toggle, true),
  Opt('versions.prefer', 'Search', 'Preferred sources', SType.text, '', main: true),
  Opt('versions.avoid', 'Search', 'Sources to rank last', SType.text, '', main: true),
  Opt('bl.enabled', 'Filter behavior', 'Use my filters', SType.toggle, true),
  Opt('bl.adult', 'Filter behavior', 'Adult content', SType.choice, 'show', choices: {'show': 'Show', 'blur': 'Blur', 'hide': 'Hide'}),
  Opt('bl.adultTags', 'Filter behavior', 'Tags that count as adult', SType.text,
      'adult, adulto, hentai, smut, erotic, erotica, pornographic, 18+, +18'),
  Opt('bl.browse', 'Filter behavior', 'Apply while browsing', SType.toggle, true),
  Opt('bl.favorites', 'Filter behavior', 'Apply to favorites', SType.toggle, false),
  Opt('bl.library', 'Filter behavior', 'Apply to my library', SType.toggle, false),
  Opt('bl.updates', 'Filter behavior', 'Apply to Updates', SType.toggle, false),
  Opt('bl.history', 'Filter behavior', 'Apply to History', SType.toggle, false),
  Opt('bl.downloads', 'Filter behavior', 'Skip hidden titles in bulk downloads', SType.toggle, false),
  Opt('bl.showCount', 'Filter behavior', 'Show how many were hidden', SType.toggle, true),
  Opt('bl.blur', 'Filter behavior', 'Blur strength', SType.slider, 14.0, min: 2, max: 40, divisions: 38),
  Opt('bl.dim', 'Filter behavior', 'Dimmed opacity', SType.slider, .3, min: .05, max: .9, divisions: 17),
  Opt('bl.account', 'Filter behavior', 'Blacklists of my site accounts', SType.choice, 'ignore', choices: {
    'ignore': 'Ignore', 'hide': 'Hide', 'blur': 'Blur', 'dim': 'Dim',
  }),
  Opt('dl.dir', 'Downloads', 'Library folder', SType.text, '', main: true, help: 'Empty: default folder'),
  Opt('dl.format', 'Downloads', 'Save as', SType.choice, 'cbz', main: true,
      choices: {'cbz': 'CBZ archive', 'folder': 'Folder of images'}),
  Opt('dl.folder', 'Downloads', 'Folder template', SType.text, '{source}/{title} [{id}]',
      help: '{source} {id} {title} {title_alt} {artist} {group} {language} {category} {uploader} {parody} {pages} {date}'),
  Opt('dl.chapter', 'Downloads', 'Chapter folder template', SType.text, '{number} {chapter}',
      help: '{number} {chapter} {id}'),
  Opt('dl.file', 'Downloads', 'Page file template', SType.text, '{page}',
      help: '{page} (required) {id}'),
  Opt('dl.galleries', 'Downloads', 'Downloads at once', SType.slider, 2.0, min: 1, max: 8, divisions: 7),
  Opt('dl.original', 'Downloads', 'Original images', SType.toggle, false, main: true),
  Opt('dl.seriesCover', 'Downloads', "Save a series' cover", SType.toggle, true),
  Opt('dl.ahead', 'Downloads', 'Keep the next chapters ready', SType.choice, 'off', main: true,
      choices: {'off': 'No', '1': '1 chapter', '2': '2 chapters', '3': '3 chapters', '5': '5 chapters', '10': '10 chapters'}),
  Opt('dl.aheadDelete', 'Downloads', 'Delete the chapters kept ready once read', SType.toggle, true),
  Opt('dl.nomedia', 'Downloads', 'Hide downloads from photo apps', SType.toggle, true, main: true),
  Opt('dl.background', 'Downloads', 'Keep downloading in the background', SType.toggle, true, main: true),
  Opt('dl.autoMetered', 'Downloads', 'Automatic downloads on mobile data', SType.toggle, false),
  Opt('dl.autoResume', 'Downloads', 'Resume unfinished downloads on start', SType.toggle, true),
  Opt('dl.syncFavs', 'Downloads', 'Download new favorites on start', SType.toggle, false),
  Opt('dl.syncDeleted', 'Downloads', 'Download deleted favorites again', SType.toggle, false),
  Opt('dl.askQuit', 'Downloads', 'Ask before quitting during downloads', SType.toggle, true, ui: 'desktop'),
  Opt('net.autoPages', 'Network', 'Pages loaded without scrolling', SType.slider, 5.0, min: 1, max: 20, divisions: 19),
  Opt('net.proxy', 'Network', 'HTTP proxy', SType.text, '', main: true, help: 'host:port'),
  Opt('net.cronet', 'Network', 'Connect through Chrome’s or Apple’s network code (Android, iOS, macOS)', SType.toggle, true),
  Opt('net.browser', 'Network', 'Browser Hon passes as', SType.choice, '',
      choices: {...browserChoices, 'reroll': 'Another, at random'}),
  Opt('net.ua', 'Network', 'User-Agent for downloads and repos', SType.text, '',
      help: 'Empty: the browser above'),
  Opt('ext.updates', 'Extensions', 'Extension updates', SType.choice, 'auto', choices: {
    'auto': 'Install automatically',
    'notify': 'Only tell me',
    'off': "Don't check",
  }),
  Opt('ext.ua', 'Network', 'User-Agent for extensions', SType.text, '',
      help: 'Empty: the browser above'),
  Opt('ext.browserCheck', 'Network', 'Pass browser checks', SType.toggle, true, main: true),
  Opt('ext.checkShow', 'Network', 'When a check needs you', SType.choice, 'inline', main: true,
      choices: {'inline': 'Say so, with a button to open it', 'open': 'Open it right away'}),
  Opt('sync.name', 'Sync', "This device's name", SType.text, '', main: true),
  Opt('sync.through', 'Sync', 'Sync through', SType.choice, 'both', main: true, choices: {'both': 'Wi-Fi and relays', 'wifi': 'Only Wi-Fi', 'relays': 'Only relays'}),
  Opt('sync.filters', 'What to sync', 'Filters', SType.toggle, true, main: true),
  Opt('sync.searches', 'What to sync', 'Searches and tabs', SType.toggle, true, main: true),
  Opt('sync.extensions', 'What to sync', 'Extensions', SType.toggle, true, main: true),
  Opt('sync.relays', 'Sync', 'Nostr relays', SType.text, 'nos.lol relay.primal.net nostr.mom relay.snort.social offchain.pub relay.nostr.net'),
  Opt('net.timeout', 'Network', 'Timeout, seconds', SType.slider, 30.0, min: 5, max: 120, divisions: 23),
  Opt('net.cacheMb', 'Network', 'Image cache, MB', SType.slider, 500.0, main: true, min: 0, max: 4000, divisions: 40,
      help: '0: off'),
  Opt('backup.every', 'Backup and reset', 'Automatic backups', SType.choice, 'off', choices: {'off': 'Off', '24': 'Every day', '168': 'Every week'}),
  Opt('priv.history', 'Privacy', 'Keep reading history', SType.toggle, true),
  Opt('update.mode', 'Hon updates', 'New versions', SType.choice, 'ask', choices: {
    'ask': 'Ask before downloading and installing',
    'auto': 'Install automatically',
    'off': "Don't check",
  }),
  Opt('update.every', 'Hon updates', 'Look for new versions', SType.choice, '24',
      choices: {'0': 'Every time Hon starts', '24': 'Once a day', '168': 'Once a week'}),
  Opt('update.metered', 'Hon updates', 'Download updates on mobile data', SType.toggle, false),
  Opt('update.url', 'Hon updates', 'Update address', SType.text, defaultUpdateUrl),
  Opt('about.whatsNew', 'About', "Show what's new after an update", SType.toggle, true),
  Opt('about.internal', 'About', 'Show developer notes in the changelog', SType.toggle, false),
];

final _byKey = {for (final o in options) o.key: o};

/// Every section, and the default order and visibility.
const allSections = [
  'library', 'updates', 'home', 'feeds', 'search', 'favorites', 'history', 'downloads', 'blacklist', 'extensions', 'settings'
];

// Phones show four and More. Search is Browse's bar and Favorites is on each source's page,
// but both can still be added, as can Feeds.
const defaultNav = ['library', 'updates', 'home', 'history', 'downloads', 'blacklist', 'extensions', 'settings'];

/// Sections added after orders could be saved, with the version that added them. Older saved
/// orders get them at the end (before Settings) so nothing new is out of reach.
const _newSections = {'extensions': 2, 'updates': 3, 'feeds': 4};
const _navVersion = 4;

/// As chords: `Ctrl+Shift+B`, `F5`, `D`, in English whatever the language.
const defaultKeys = <String, List<String>>{
  'next': ['Arrow Right', 'Space', 'Page Down', 'D'],
  'prev': ['Arrow Left', 'Page Up', 'A'],
  'first': ['Home'],
  'last': ['End'],
  'skipNext': ['Shift+Arrow Right', 'Shift+Page Down'],
  'skipPrev': ['Shift+Arrow Left', 'Shift+Page Up'],
  'nextChapter': ['N', 'Ctrl+Arrow Right'],
  'prevChapter': ['Shift+N', 'Ctrl+Arrow Left'],
  'pageMenu': ['Context Menu', 'Shift+F10'],
  'menu': ['M', 'Enter'],
  'auto': ['P'],
  'mode': ['R'],
  'shift': ['S'],
  'fullscreen': ['F'],
  'close': ['Escape'],
  'zoomIn': ['Ctrl+=', 'Ctrl++'],
  'zoomOut': ['Ctrl+-'],
  'zoomReset': ['Ctrl+0'],
  'app.search': ['Ctrl+K', 'Ctrl+F'],
  'app.back': ['Alt+Arrow Left', 'Escape'],
  'app.refresh': ['F5', 'Ctrl+R'],
  'app.sidebar': ['Ctrl+B'],
  'app.fullscreen': ['F11'],
  'app.settings': ['Ctrl+,'],
  'app.blacklist': ['Ctrl+Shift+B'],
  'app.selectAll': ['Ctrl+A'],
  'app.zoomIn': ['Ctrl+=', 'Ctrl++'],
  'app.zoomOut': ['Ctrl+-'],
};

class Settings extends ChangeNotifier with Store {
  final JsonFile? _file;
  Map<String, dynamic> _v = {};
  Settings([this._file]);

  /// Where settings.json lives; null in memory.
  File? get file => _file?.file;

  JsonFile? get store => _file;

  Future<void> load() async {
    final j = await _file?.readAs(_object);
    if (j != null) _v = _read(j);
    // Older versions stored values even when they were the default.
    _v.removeWhere((k, v) => _byKey[k] != null && v == _byKey[k]!.def);
    _cacheRules = null;
  }

  /// Which defaults a file was written with. Before 2 the theme's was Dark, and one left there
  /// isn't in the file. Before 3 manga opened in Reading mode.
  static const _version = 'settings.version';

  static Map<String, dynamic> _read(Map<String, dynamic> m) => {
        if (m[_version] == null) 'theme.mode': 'dark',
        for (final e in _renamed(m).entries)
          if (e.key != _version) e.key: e.value,
      };

  /// Animations were a switch, on by default, before they could follow the system. A Reading mode
  /// picked before manga had its own was picked for manga too. The language and the downloaded mark
  /// on covers were switches. Keys added in Spanish were kept in it.
  static Map<String, dynamic> _renamed(Map<String, dynamic> m) => {
        if (m['reader.mode'] case final String mode when mode != 'ltr' && mode != 'rtl' && !(m[_version] is num && m[_version] as num >= 3)) 'reader.modeManga': mode,
        if (m['theme.animations'] == false) 'theme.motion': 'off',
        if (m['grid.badgeLang'] == false) 'grid.language': 'never',
        if (m['grid.badgeSaved'] == false) 'grid.saved': 'never',
        for (final e in m.entries)
          if (e.key == 'keys' && e.value is Map)
            'keys': {
              for (final MapEntry(:key, :value) in (e.value as Map).entries)
                key: value is List ? [for (final k in value) k is String ? k.replaceFirst('Mayús+', 'Shift+').replaceFirst(RegExp(r'Espacio$'), 'Space') : k] : value,
            }
          else if (!const {'theme.animations', 'grid.badgeLang', 'grid.badgeSaved'}.contains(e.key))
            e.key: e.value,
      };

  Map<String, dynamic> get _written => {..._v, _version: 3};

  Future<void> flush() async => _file?.flush();

  /// [flush], failing too when the file couldn't be opened and so is never written over.
  Future<void> save() async {
    try {
      await flush();
    } on Exception catch (e) {
      throw e is FileSystemException ? e : FileSystemException('$e');
    }
    if (_file case final f? when f.unsaved) throw FileSystemException(f.unreadable ?? f.error ?? '');
  }

  static Map<String, dynamic> _object(Object? j) => j is Map<String, dynamic> ? j : throw const FormatException('Not an object');

  dynamic _r(String k) {
    read(k);
    return _v[k];
  }

  dynamic raw(String k) => _r(k);
  // The browser drawn for this install is its default: no reset arrow, and a reset goes back to it.
  bool isDefault(String k) => k == 'net.browser' ? s(k) == _r('net.drawn') : _r(k) == null;

  Object _get(String k) {
    final d = _byKey[k]!.def, v = _r(k);
    if (v == null) return d;
    if (d is double && v is num) return v.toDouble();
    if (d is int && v is num) return v.toInt();
    if (v.runtimeType == d.runtimeType) return v as Object;
    return d;
  }

  bool b(String k) => _get(k) as bool;
  double d(String k) => _get(k) as double;
  int i(String k) => (_get(k) as num).round();
  String s(String k) {
    final v = _get(k) as String, o = _byKey[k]!;
    return o.type == SType.choice && !o.open && !o.choices.containsKey(v) ? o.def as String : v;
  }

  /// The part ([versionOf]) that moves only when chapter filters may have changed, so what's
  /// worked out from them (every title's unread count) survives other settings changing, like
  /// What's new noting a version.
  static const chapterPart = 'chapters';

  static bool _chapterKey(String k) => k == 'chapterFilters' || k.startsWith('chapters.');

  /// Each key is a part, and so is its group, `theme.` for `theme.mode`.
  static Iterable<String> partsOf(String k) sync* {
    yield k;
    final dot = k.indexOf('.');
    if (dot > 0) yield k.substring(0, dot + 1);
    if (_chapterKey(k)) yield chapterPart;
  }

  @override
  bool covers(Object part, Object key) =>
      part == key || (part is String && key is String && (part.endsWith('.') ? key.startsWith(part) : part == chapterPart && _chapterKey(key)));

  /// Setting the default removes the key, so it follows the default if a later version changes it.
  /// Setting the value it already has tells nobody.
  void set(String k, Object? v) {
    final def = _byKey[k]?.def;
    final next = Map.of(_v);
    if (v == null || v == def) { // num compares by value: 200 == 200.0
      next.remove(k);
    } else {
      next[k] = v;
    }
    _replace(next);
  }

  /// [set], of several at once.
  void setAll(Map<String, Object?> values) => _replace({
        for (final e in _v.entries)
          if (!values.containsKey(e.key)) e.key: e.value,
        for (final e in values.entries)
          if (e.value != null && e.value != _byKey[e.key]?.def) e.key: e.value,
      });

  void resetGroup(String g) {
    final next = Map.of(_v);
    for (final o in options.where((o) => o.group == g)) {
      next.remove(o.key);
    }
    if (g == 'Search') next.remove('versions.apart');
    _replace(_placed(next));
  }

  void resetAll() => _replace(_placed({}));

  /// Tells the parts of every key whose value is not the same as before.
  void _replace(Map<String, dynamic> next) {
    final moved = {
      for (final k in {..._v.keys, ...next.keys})
        if (!_same(_v[k], next[k])) k,
    };
    if (moved.isEmpty) return;
    _v = next;
    if (moved.contains('rules')) _cacheRules = null;
    _file?.schedule(() => _written);
    changed({for (final k in moved) ...partsOf(k)});
  }

  static bool _same(Object? a, Object? b) =>
      a == b || ((a is List || a is Map) && (b is List || b is Map) && jsonEncode(a) == jsonEncode(b));

  /// Never includes a proxy login (user:pass@host).
  Map<String, dynamic> export() => {
        for (final e in _written.entries)
          if (e.key != 'lib.rest' && e.key != 'lib.folderAsked')
          e.key: e.key == 'net.proxy' ? _noLogin(e.value) : e.value
      };

  static String _noLogin(Object? proxy) => '$proxy'.replaceFirst(RegExp(r'^.*@'), '');

  void import(Map<String, dynamic> m) => _replace(_placed(_read(m)..remove('lib.rest')..remove('lib.folderAsked')));

  /// Whether [j] is what [export] writes, and not another file of Hon's.
  static bool isExport(Object? j) => j is Map<String, dynamic> && !j.containsKey('entries') && _renamed(j).keys.any((k) => _byKey.containsKey(k) || const {'rules', 'nav', 'tabs'}.contains(k));

  // Of this device, or of what was already asked on it: a backup's don't replace them.
  static const _ofDevice = {
    ..._place, 'reader.dim', 'reader.warm', 'ui.window', 'ui.renderer', 'net.browser', 'net.drawn', 'backup.every', 'backup.dir', 'backup.last', 'backup.mark', 'sync.name', 'sync.filters', 'sync.searches', 'sync.extensions', 'update.skip', 'update.checked', 'about.seen',
  };
  static const _asked = {'ui.languageAsked', 'bl.adultAsked', 'lib.downloadsMoved', 'chapters.browseHints'};

  /// Those of a backup, [m], in the place of these; or with [add], only what isn't set here, and
  /// lists and per-title settings joined. [folder]: the library folder of [m] can be used here.
  void fromBackup(Map<String, dynamic> m, {required bool add, bool folder = false}) {
    // What another device left at its default isn't something to add here.
    m = add ? (_renamed(m)..remove(_version)) : _read(m);
    Object? join(String k, Object? ours, Object? theirs) {
      if (ours is Map && theirs is Map) return {...theirs, ...ours};
      if (ours is! List || theirs is! List || !const {'rules', 'tabs', 'savedSearches', 'catalogue.tabs'}.contains(k)) return ours ?? theirs;
      final had = {for (final x in ours) jsonEncode(x)};
      return [...ours, for (final x in theirs) if (had.add(jsonEncode(x))) x];
    }

    bool ofDevice(String k) => _ofDevice.contains(k) && !(k == 'dl.dir' && folder && !keepsFolder && _v[k] == null);
    _replace({
      for (final e in _v.entries)
        if (add || ofDevice(e.key) || _asked.contains(e.key)) e.key: e.value,
      for (final e in m.entries)
        if (!ofDevice(e.key)) e.key: add ? join(e.key, _v[e.key], e.value) : e.key == 'net.proxy' && e.value == _noLogin(_v[e.key]) ? _v[e.key] : e.value,
    });
  }

  /// Where backups are saved by themselves; empty until the user picks a folder.
  String get backupDir => _r('backup.dir') as String? ?? '';
  set backupDir(String v) => set('backup.dir', v.isEmpty ? null : v);

  /// When one last was.
  DateTime? get backupLast => DateTime.tryParse('${_r('backup.last')}');
  set backupLast(DateTime? v) => set('backup.last', v?.toIso8601String());

  /// Tells this device's backups from another's in the same folder.
  String get backupMark {
    if (_r('backup.mark') case final String m) return m;
    final m = math.Random().nextInt(1 << 20).toRadixString(36).padLeft(4, '0');
    set('backup.mark', m);
    return m;
  }

  /// Every value as it is, for [restore].
  Map<String, dynamic> snapshot() => {..._v};
  void restore(Map<String, dynamic> values) => _replace({...values});

  List<BlRule>? _cacheRules;
  List<BlRule> get rules {
    read('rules');
    return _cacheRules ??= [
      for (final r in (_v['rules'] as List? ?? [])) if (r is Map) BlRule.fromJson(r)
    ];
  }
  set rules(List<BlRule> r) => set('rules', [for (final x in r) x.toJson()]);

  RuleSet? _ruleSet;
  (List<BlRule>, Object?)? _ruleSetOf;

  /// The rules of the lists that are on.
  RuleSet get ruleSet {
    final now = (rules, _r('disabledLists') as Object?);
    if (_ruleSet == null || !identical(_ruleSetOf?.$1, now.$1) || !identical(_ruleSetOf?.$2, now.$2)) {
      _ruleSet = RuleSet(now.$1, disabledLists);
      _ruleSetOf = now;
    }
    return _ruleSet!;
  }

  /// What the user did to a list as it was [before], done to it as it is now: a dialog or an Undo
  /// may have been open while another device's changes came in.
  void _edit(String k, List<Object?> before, List<Object?> after, List<Object?> now) {
    List<String> said(List<Object?> l) => [for (final x in l) jsonEncode(x)];
    set(k, [for (final s in editedList(said(before), said(after), said(now))) jsonDecode(s)]);
  }

  void editRules(List<BlRule> before, List<BlRule> after) => _edit('rules', before, after, rules);
  void editTabs(List<FeedTab> before, List<FeedTab> after) => _edit('tabs', before, after, tabs);
  void editSaved(List<FeedTab> before, List<FeedTab> after) => _edit('savedSearches', before, after, saved);
  void editCatalogueTabs(List<CatalogueTab> before, List<CatalogueTab> after) => _edit('catalogue.tabs', before, after, catalogueTabs);

  Set<String> get disabledLists => (_r('disabledLists') as List? ?? []).cast<String>().toSet();
  set disabledLists(Set<String> s) => set('disabledLists', s.toList());

  List<String> get lists => {'Default', for (final r in rules) r.list}.toList();

  /// Everything [verdict] reads.
  static const filterParts = ['bl.', 'rules', 'disabledLists'];

  Verdict verdict(dynamic g, String where) {
    if (where == 'none' || !b('bl.enabled') || !b('bl.$where')) return const Verdict();
    var v = ruleSet.judge(g);
    if (v.action == null && v.rule != null) return v;
    if (v.action == null && g.accountBlacklisted) {
      final a = s('bl.account');
      if (a != 'ignore') v = Verdict(BlAction.values.byName(a));
    }
    final adult = s('bl.adult');
    if (adult == 'show') return v;
    final a = BlAction.values.byName(adult);
    return (v.action == null || a.index < v.action!.index) && isAdult(g) ? Verdict(a) : v;
  }

  /// Whether a source says all it has is adult; the app asks its extensions.
  bool Function(String source) adultSource = (_) => false;

  Set<String> _adultTags = const {};
  String? _adultTagsText;

  static String _tagWords(String t) => t.trim().toLowerCase().replaceAll('_', ' ');

  /// By its source, or by a tag of `bl.adultTags`.
  bool isAdult(Gallery g) {
    final text = s('bl.adultTags');
    if (text != _adultTagsText) {
      _adultTagsText = text;
      _adultTags = {for (final t in text.split(',')) if (t.trim().isNotEmpty) _tagWords(t)};
    }
    if (adultSource(g.source)) return true;
    if (_adultTags.isEmpty) return false;
    return g.category.isNotEmpty && _adultTags.contains(_tagWords(g.category)) ||
        g.tags.any((t) => _adultTags.contains(_tagWords(t.name)) || _adultTags.contains(_tagWords(t.key)));
  }

  /// Whether adult content is hidden while browsing.
  bool get hidesAdult => b('bl.enabled') && b('bl.browse') && s('bl.adult') == 'hide';

  /// Whether searches of many sources leave [source] out: all it has is hidden as adult, and no
  /// rule of the user's could let some of it through.
  bool skipsSource(String source) =>
      hidesAdult &&
      adultSource(source) &&
      !rules.any((r) =>
          r.enabled && r.action == BlAction.allow && !disabledLists.contains(r.list) && (r.sources.isEmpty || r.sources.contains(source)));

  List<String> get nav {
    final saved = (_r('nav') as List?)?.cast<String>();
    final l = saved?.where(allSections.contains).toSet().toList() ?? [...defaultNav];
    if (saved != null) {
      final was = (_r('navVersion') as num?)?.toInt() ?? 1;
      for (final MapEntry(key: n, value: v) in _newSections.entries) {
        if (v <= was || l.contains(n)) continue;
        // Updates goes next to the library, Feeds (Browse's tabs before) next to Browse, anything else
        // before Settings.
        final at = n == 'updates' && l.contains('library')
            ? l.indexOf('library') + 1
            : n == 'feeds' && l.contains('home')
                ? l.indexOf('home') + 1
            : l.contains('settings')
                ? l.indexOf('settings')
                : l.length;
        l.insert(at, n);
      }
    }
    // Settings must stay reachable, and the bars need two entries.
    if (!l.contains('settings')) l.add('settings');
    if (l.length < 2) l.insert(0, 'home');
    return l;
  }

  set nav(List<String> l) {
    // Saved even when the order is the same, so sections added later aren't put in again.
    final newer = _v['navVersion'] != _navVersion;
    _v['navVersion'] = _navVersion;
    set('nav', l);
    if (newer) _file?.schedule(() => _written);
  }

  List<FeedTab> get tabs {
    return [for (final t in (_r('tabs') as List? ?? [])) if (t is Map) FeedTab.fromJson(t)];
  }

  set tabs(List<FeedTab> t) => set('tabs', [for (final x in t) x.toJson()]);

  /// The catalogue's tabs, in order; its own until the user changes them.
  List<CatalogueTab> get catalogueTabs {
    final saved = _r('catalogue.tabs');
    if (saved is! List) return defaultCatalogueTabs;
    return [for (final t in saved) if (t is Map) CatalogueTab.fromJson(t)];
  }

  set catalogueTabs(List<CatalogueTab> t) => set('catalogue.tabs', [for (final x in t) x.toJson()]);

  List<FeedTab> get saved =>
      [for (final t in (_r('savedSearches') as List? ?? [])) if (t is Map) FeedTab.fromJson(t)];
  set saved(List<FeedTab> t) => set('savedSearches', [for (final x in t) x.toJson()]);

  List<FeedTab> get recent =>
      [for (final t in (_r('recentSearches') as List? ?? [])) if (t is Map) FeedTab.fromJson(t)];
  set recent(List<FeedTab> t) => set('recentSearches', [for (final x in t) x.toJson()]);

  /// [t] was searched for: first of the recent ones, once ([same] says which are alike).
  void searched(FeedTab t, String Function(FeedTab) same) {
    if (!b('search.history') || private) return;
    final k = same(t);
    recent = [t, ...recent.where((r) => same(r) != k)].take(30).toList();
  }

  /// While on, what is read, searched and opened leaves no trace: no history, recent searches or
  /// recently opened sources. What the user marks or adds still counts. Never saved, so it can't
  /// stay on unnoticed.
  bool get private => _private;
  bool _private = false;
  set private(bool v) {
    if (v == _private) return;
    _private = v;
    changed(const ['priv.private']);
  }

  /// Whether Hon asked for a language (the first start since it has more than one).
  bool get languageAsked => _r('ui.languageAsked') == true;
  set languageAsked(bool v) => set('ui.languageAsked', v ? true : null);

  /// Whether a new install asked about adult content.
  bool get adultAsked => _r('bl.adultAsked') == true;
  set adultAsked(bool v) => set('bl.adultAsked', v ? true : null);

  /// Whether the user chose where the library goes, where Hon asks.
  bool get folderAsked => _r('lib.folderAsked') == true;
  set folderAsked(bool v) => set('lib.folderAsked', v ? true : null);

  /// Folders the library was in that still hold titles to bring.
  List<String> get libraryRest => (_r('lib.rest') as List? ?? const []).cast<String>();
  set libraryRest(List<String> v) => set('lib.rest', v.isEmpty ? null : v);

  /// Both at once: with only one saved, the titles left behind would be in neither.
  void libraryAt(String? dir, List<String> rest) => _replace({
        for (final e in _v.entries)
          if (e.key != 'dl.dir' && e.key != 'lib.rest') e.key: e.value,
        'dl.dir': ?dir,
        if (rest.isNotEmpty) 'lib.rest': rest,
      });

  /// A reset or an import leaves the library where it is: where Hon asks for the folder, only
  /// that question and the Library folder setting change it, since they bring the titles along.
  bool keepsFolder = false;
  static const _place = ['dl.dir', 'lib.rest', 'lib.folderAsked'];

  Map<String, dynamic> _placed(Map<String, dynamic> next) => !keepsFolder
      ? next
      : {
          for (final e in next.entries)
            if (!_place.contains(e.key)) e.key: e.value,
          for (final k in _place)
            if (_v.containsKey(k)) k: _v[k],
        };

  /// Whether the user was told downloads left the library.
  bool get downloadsMoved => _r('lib.downloadsMoved') == true;
  set downloadsMoved(bool v) => set('lib.downloadsMoved', v ? true : null);

  String? get libraryTab => _r('lib.lastTab') as String?;
  // Shown nowhere, so listeners aren't told: a category swipe would rebuild the whole app.
  set libraryTab(String? id) {
    if (id == null) {
      _v.remove('lib.lastTab');
    } else {
      _v['lib.lastTab'] = id;
    }
    _file?.schedule(() => _written);
  }

  /// How often a long chapter list showed how it's browsed.
  int get browseHints => switch (_r('chapters.browseHints')) { final int n => n, _ => 0 };
  set browseHints(int n) {
    if (n == browseHints) return;
    _v['chapters.browseHints'] = n;
    _file?.schedule(() => _written);
  }

  /// The desktop window's size and whether it was maximized, as Hon was last left.
  ({double width, double height, bool maximized})? get window => switch (_r('ui.window')) {
        {'width': final num w, 'height': final num h, 'maximized': final bool m} => (width: w.toDouble(), height: h.toDouble(), maximized: m),
        _ => null,
      };
  // Shown nowhere, so listeners aren't told.
  set window(({double width, double height, bool maximized})? v) {
    if (v == null) {
      _v.remove('ui.window');
    } else {
      _v['ui.window'] = {'width': v.width, 'height': v.height, 'maximized': v.maximized};
    }
    _file?.schedule(() => _written);
  }

  /// What Hon tells sites it is, unless the user typed one.
  String agentFor(String key) {
    final typed = s(key).trim();
    return typed.isNotEmpty ? typed : browserAgent(s('net.browser'));
  }

  /// Draws this install's browser on first start, and again when the user asks for another
  /// (`reroll`). A reset goes back to the one drawn.
  void ensureBrowser({String? before}) {
    final now = s('net.browser');
    if (browserChoices.containsKey(now)) {
      _v['net.drawn'] ??= now; // drawn before Hon kept the draw apart
      return;
    }
    final drawn = _r('net.drawn') as String?;
    if (_r('net.browser') != 'reroll' && browserChoices.containsKey(drawn)) {
      set('net.browser', drawn);
      return;
    }
    final pick = pickBrowser(not: before ?? drawn);
    _v['net.drawn'] = pick;
    set('net.browser', pick);
  }

  /// Pinned to the top of Browse › Sources, in order.
  List<String> get pinnedSources => [...?(_r('browse.pinned') as List?)?.whereType<String>()];
  set pinnedSources(List<String> ids) => set('browse.pinned', ids.isEmpty ? null : ids);

  /// Browse lists only sources in these languages (and those that name none). Empty: all.
  /// Copies the user said are different titles, as `apartKey`s.
  Set<String> get versionsApart => {...?(_r('versions.apart') as List?)?.whereType<String>()};
  set versionsApart(Set<String> keys) => set('versions.apart', keys.isEmpty ? null : (keys.toList()..sort()));

  List<String> get browseLanguages => [...?(_r('browse.languages') as List?)?.whereType<String>()];
  set browseLanguages(List<String> codes) => set('browse.languages', codes.isEmpty ? null : codes);

  /// When each source was last opened, and how often: id → [epoch ms, count].
  Map<String, ({DateTime last, int count})> get sourceUse => {
        for (final MapEntry(:key, :value) in ((_r('browse.used') as Map?) ?? const {}).entries)
          if (key is String && value is List && value.length == 2 && value[0] is int && value[1] is int)
            key: (last: DateTime.fromMillisecondsSinceEpoch(value[0] as int), count: value[1] as int),
      };
  void openedSource(String id) {
    if (private) return;
    final m = {for (final MapEntry(:key, :value) in sourceUse.entries) key: [value.last.millisecondsSinceEpoch, value.count]};
    m[id] = [DateTime.now().millisecondsSinceEpoch, (m[id]?[1] ?? 0) + 1];
    set('browse.used', m);
  }

  /// Adding to the library also adds to the account's favorites on these.
  Set<String> get mirrorFavorites => {...?(_r('lib.mirror') as List?)?.whereType<String>()};
  set mirrorFavorites(Set<String> ids) => set('lib.mirror', ids.isEmpty ? null : ids.toList());

  List<String> keysFor(String action) =>
      ((_r('keys') as Map?)?[action] as List?)?.cast<String>() ?? defaultKeys[action]!;
  void setKeys(String action, List<String>? k) {
    final m = Map<String, dynamic>.from(_r('keys') as Map? ?? {});
    final def = defaultKeys[action];
    k == null || (def != null && listEquals(k, def)) ? m.remove(action) : m[action] = k;
    set('keys', m.isEmpty ? null : m);
  }
}

class FeedTab {
  String name, source;
  SearchQuery query;
  FeedTab(this.name, this.source, this.query);
  Map<String, dynamic> toJson() => {'name': name, 'source': source, 'query': query.toJson()};
  factory FeedTab.fromJson(Map j) => FeedTab('${j['name'] ?? ''}', '${j['source'] ?? ''}',
      SearchQuery.fromJson(j['query'] as Map? ?? {}));
}
