import 'dart:io';
import 'package:flutter/foundation.dart';

import 'blacklist.dart';
import 'query.dart';
import 'store.dart';
import 'update_manifest.dart' show defaultUpdateUrl;
import 'user_agents.dart';
import 'generation.dart';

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
  const Opt(this.key, this.group, this.title, this.type, this.def,
      {this.help = '', this.min = 0, this.max = 1, this.divisions = 0, this.choices = const {}, this.ui = '', this.open = false});
}

const tapChoices = {
  'prev': 'Previous page', 'next': 'Next page', 'menu': 'Toggle menu', 'none': 'Nothing',
};

const options = <Opt>[
  Opt('theme.mode', 'Appearance', 'Theme', SType.choice, 'dark',
      choices: {'system': 'Follow system', 'light': 'Light', 'dark': 'Dark'}),
  Opt('theme.seed', 'Appearance', 'Accent color', SType.color, 0xFFE0436B),
  Opt('theme.variant', 'Appearance', 'Color style', SType.choice, 'tonalSpot', choices: {
    'tonalSpot': 'Balanced', 'vibrant': 'Vibrant', 'expressive': 'Expressive',
    'neutral': 'Neutral', 'monochrome': 'Monochrome', 'fidelity': 'Exact accent',
  }),
  Opt('theme.black', 'Appearance', 'Pure black background', SType.toggle, false,
      help: 'Only affects the dark theme'),
  Opt('theme.textScale', 'Appearance', 'Text size', SType.slider, 1.0, min: .7, max: 1.8, divisions: 22),
  Opt('theme.uiScale', 'Appearance', 'App size', SType.slider, 1.0, min: .7, max: 1.5, divisions: 16,
      help: 'Makes everything bigger or smaller, not only the text'),
  Opt('theme.density', 'Appearance', 'Compact controls', SType.toggle, false),
  Opt('theme.surface', 'Appearance', 'Backgrounds', SType.choice, 'neutral',
      choices: {'neutral': 'Neutral gray', 'tinted': 'Tinted with accent'}),
  Opt('theme.borders', 'Appearance', 'Outline panels and cards', SType.toggle, true,
      help: 'Makes sections easier to tell apart'),
  Opt('theme.font', 'Appearance', 'Font', SType.text, '', help: 'Any installed font name, e.g. Noto Sans. Empty = system default'),
  Opt('ui.layout', 'Appearance', 'Interface', SType.choice, 'auto',
      choices: {'auto': 'Automatic', 'desktop': 'Desktop', 'touch': 'Touch'},
      help: 'Desktop: sidebar, right-click menus, shortcuts. Touch: bars and sheets'),
  Opt('ui.style', 'Appearance', 'Style', SType.choice, 'auto', ui: 'touch',
      choices: {'auto': 'Automatic', 'ios': 'iOS', 'material': 'Android'},
      help: 'Automatic: iOS on iPhone and iPad, Android elsewhere. Tab bar, titles, menus, dialogs and text sizes'),
  Opt('ui.renderer', 'Appearance', 'Linux display mode', SType.choice, 'auto',
      choices: {'auto': 'Automatic', 'wayland': 'Wayland', 'x11': 'X11 / XWayland', 'software': 'Software (no GPU)'},
      help: 'Change this if the window flickers. Automatic uses XWayland on NVIDIA. Takes effect on next start'),
  Opt('side.mode', 'Appearance', 'Sidebar', SType.choice, 'auto',
      choices: {'auto': 'Collapse when narrow', 'full': 'Always full', 'icons': 'Icons only'}, help: 'Desktop interface', ui: 'desktop'),
  Opt('side.width', 'Appearance', 'Sidebar width', SType.slider, 224.0, min: 170, max: 360, divisions: 19, help: 'Desktop interface', ui: 'desktop'),
  Opt('side.groups', 'Appearance', 'Sidebar group headings', SType.toggle, true),
  Opt('side.feeds', 'Appearance', 'Show feeds in the sidebar', SType.toggle, true, help: 'Desktop interface', ui: 'desktop'),
  Opt('side.saved', 'Appearance', 'Show saved searches in the sidebar', SType.toggle, true),
  Opt('side.categories', 'Appearance', 'Show library categories in the sidebar', SType.toggle, true, help: 'Desktop interface', ui: 'desktop'),
  Opt('side.badges', 'Appearance', 'Show counts in the sidebar', SType.toggle, true),
  Opt('theme.animations', 'Appearance', 'Animations', SType.toggle, true),
  Opt('ui.haptics', 'Appearance', 'Vibrate on long-press', SType.toggle, true, ui: 'touch'),
  Opt('ui.hideBars', 'Appearance', 'Hide bars while scrolling', SType.toggle, true, ui: 'touch',
      help: 'Scroll up to bring them back'),
  Opt('ui.fabFold', 'Appearance', 'Fold button labels while scrolling', SType.toggle, true, ui: 'touch',
      help: 'A floating button like Download all shrinks to its icon as the list scrolls down, and gets its label back at the top'),
  Opt('ui.tapOutside', 'Appearance', 'Tap outside a text box to close the keyboard', SType.toggle, true, ui: 'touch'),
  Opt('ui.columns', 'Appearance', 'Two columns on wide screens', SType.toggle, true, ui: 'touch',
      help: 'Tablets: gallery page beside its cover, settings beside their list'),
  Opt('nav.style', 'Appearance', 'Navigation placement', SType.choice, 'auto', ui: 'touch',
      help: 'Automatic: tab bar at the top on tablets, bottom bar on phones (a side rail in landscape with the Android style). '
          'The sidebar needs a wide screen; narrower ones show the side rail',
      choices: {'auto': 'Automatic', 'bottom': 'Bottom bar', 'rail': 'Side rail', 'top': 'Tab bar at the top', 'sidebar': 'Sidebar'}),
  Opt('nav.frosted', 'Appearance', 'Frosted tab bar', SType.toggle, true, ui: 'touch',
      help: 'The floating tab bar (iOS style, and tablets) blurs the page behind it. Off: a solid bar'),
  Opt('nav.labels', 'Appearance', 'Show navigation labels', SType.toggle, true, help: 'Touch interface', ui: 'touch'),
  Opt('nav.badges', 'Appearance', 'Show download and new chapter counts', SType.toggle, true, ui: 'touch'),
  Opt('nav.search', 'Appearance', 'Search bar on Browse', SType.toggle, true, help: 'Searches all sources at once'),
  Opt('nav.back', 'Appearance', 'Back button in a section', SType.choice, 'first', ui: 'touch',
      help: 'When there is nothing left to go back to',
      choices: {'first': 'Go to the first section', 'previous': 'Go to the previous section', 'exit': 'Leave the app'}),
  Opt('grid.layout', 'Gallery grid', 'Layout', SType.choice, 'overlay', choices: {
    'cover': 'Cover + title', 'overlay': 'Title over cover', 'bare': 'Cover only', 'list': 'Detailed list',
  }),
  Opt('grid.width', 'Gallery grid', 'Cover width', SType.slider, 170.0, min: 90, max: 420, divisions: 33),
  Opt('grid.aspect', 'Gallery grid', 'Cover shape (width ÷ height)', SType.slider, .7, min: .5, max: 1.5, divisions: 20),
  Opt('grid.gap', 'Gallery grid', 'Spacing', SType.slider, 8.0, min: 0, max: 32, divisions: 32),
  Opt('grid.radius', 'Gallery grid', 'Corner radius', SType.slider, 10.0, min: 0, max: 32, divisions: 32),
  Opt('grid.fit', 'Gallery grid', 'Cover fit', SType.choice, 'cover',
      choices: {'cover': 'Fill (crop)', 'contain': 'Fit whole cover'}),
  Opt('grid.titleLines', 'Gallery grid', 'Title lines', SType.slider, 2.0, min: 1, max: 5, divisions: 4),
  Opt('grid.titleLang', 'Gallery grid', 'Title language', SType.choice, 'main',
      choices: {'main': 'English / romanized', 'alt': 'Japanese when available'}),
  Opt('grid.hover', 'Gallery grid', 'Quick buttons on mouse hover', SType.toggle, true, ui: 'desktop'),
  Opt('grid.longPress', 'Gallery grid', 'Long-press on a cover', SType.choice, 'menu', ui: 'touch',
      choices: {'menu': 'Show actions', 'select': 'Select several', 'read': 'Read', 'download': 'Download', 'none': 'Nothing'}),
  Opt('grid.badgePages', 'Gallery grid', 'Show page count', SType.toggle, true),
  Opt('grid.badgeLang', 'Gallery grid', 'Show language', SType.toggle, true),
  Opt('grid.badgeSource', 'Gallery grid', 'Show source', SType.toggle, false),
  Opt('grid.badgeRating', 'Gallery grid', 'Show rating / favorites', SType.toggle, false),
  Opt('grid.badgeUnread', 'Gallery grid', 'Show unread chapters in the library', SType.toggle, true,
      help: 'On series, in place of the chapter count while some are left to read'),
  Opt('grid.badgeLibrary', 'Gallery grid', 'Mark titles in your library', SType.toggle, true),
  Opt('grid.badgeSaved', 'Gallery grid', 'Mark downloaded galleries', SType.toggle, true),
  Opt('grid.hideSaved', 'Gallery grid', 'Hide already downloaded while browsing', SType.toggle, false),
  Opt('detail.cover', 'Gallery page', 'Cover', SType.choice, 'side', ui: 'touch',
      choices: {'side': 'Beside the title', 'large': 'Large, above the title', 'none': 'Hidden'}),
  Opt('detail.bar', 'Gallery page', 'Keep the buttons at the bottom', SType.toggle, true, ui: 'touch'),
  Opt('fav.askFolder', 'Gallery page', 'Ask which favorites folder', SType.toggle, true,
      help: 'When adding to favorites on a site whose account has folders. Off: the site picks'),
  Opt('detail.chapterOrder', 'Gallery page', 'Chapters', SType.choice, 'newest',
      choices: {'newest': 'Newest first', 'oldest': 'Oldest first'}),
  Opt('chapters.languages', 'Gallery page', 'Chapter languages', SType.text, '',
      help: "Language codes like en, es, pt-br, for series you haven't filtered yourself. Empty = every language"),
  Opt('chapters.onePerNumber', 'Gallery page', 'One copy of each chapter', SType.toggle, false,
      help: "When several groups have the same chapter, for series you haven't filtered yourself"),
  Opt('detail.chapterLongPress', 'Gallery page', 'Long-press on a chapter', SType.choice, 'menu', ui: 'touch',
      choices: {'menu': 'Show actions', 'select': 'Select several'}),
  Opt('detail.tagTap', 'Gallery page', 'Tapping a tag', SType.choice, 'search',
      choices: {'search': 'Searches it', 'menu': 'Shows its actions'}),
  Opt('detail.tagLabels', 'Gallery page', 'Tag group names', SType.choice, 'above', ui: 'touch',
      choices: {'above': 'Above the tags', 'side': 'Beside the tags'}),
  Opt('reader.mode', 'Reader', 'Reading mode', SType.choice, 'ltr', choices: {
    'ltr': 'Left to right', 'rtl': 'Right to left', 'vertical': 'Vertical pages', 'webtoon': 'Continuous scroll',
  }),
  Opt('reader.double', 'Reader', 'Two pages side by side', SType.choice, 'tablet',
      choices: {'never': 'Never', 'tablet': 'Tablets in landscape', 'landscape': 'In landscape', 'always': 'Always'}),
  Opt('reader.coverAlone', 'Reader', 'First page alone in two-page mode', SType.toggle, true),
  Opt('reader.joinStrips', 'Reader', 'Join thin strips to the page before', SType.toggle, true,
      help: 'Some uploads cut each page into a page and a thin strip. In page modes, a page as wide as the one before and under a quarter of its height is shown under it'),
  Opt('reader.fit', 'Reader', 'Page fit', SType.choice, 'contain', choices: {
    'contain': 'Whole page', 'width': 'Fit width', 'height': 'Fit height', 'none': 'Original size',
  }),
  Opt('reader.background', 'Reader', 'Background', SType.color, 0xFF000000),
  Opt('reader.gap', 'Reader', 'Gap between pages (continuous)', SType.slider, 0.0, min: 0, max: 64, divisions: 32),
  Opt('reader.maxWidth', 'Reader', 'Max page width, % (continuous)', SType.slider, 100.0, min: 20, max: 100, divisions: 16),
  Opt('reader.preload', 'Reader', 'Pages to preload', SType.slider, 3.0, min: 0, max: 12, divisions: 12),
  Opt('reader.doubleTapZoom', 'Reader', 'Double-tap zoom level', SType.slider, 2.5, min: 1, max: 6, divisions: 20),
  Opt('reader.tapLeft', 'Reader', 'Tap left side', SType.choice, 'prev', choices: tapChoices,
      help: 'Physical side of the screen, whatever the reading direction'),
  Opt('reader.tapCenter', 'Reader', 'Tap center', SType.choice, 'menu', choices: tapChoices),
  Opt('reader.tapRight', 'Reader', 'Tap right side', SType.choice, 'next', choices: tapChoices),
  Opt('reader.tapZone', 'Reader', 'Side tap zone size, %', SType.slider, 30.0, min: 5, max: 50, divisions: 9),
  Opt('reader.fullscreen', 'Reader', 'Hide system bars while reading', SType.toggle, true),
  Opt('reader.pageNumber', 'Reader', 'Always show page number', SType.toggle, false),
  Opt('reader.resume', 'Reader', 'Resume where you left off', SType.toggle, true),
  Opt('reader.wheel', 'Reader', 'Mouse wheel', SType.choice, 'page', ui: 'desktop',
      choices: {'page': 'Turn pages', 'zoom': 'Zoom'}, help: 'Ctrl + wheel always zooms. Continuous mode always scrolls'),
  Opt('reader.hoverMenu', 'Reader', 'Show bars when the mouse nears an edge', SType.toggle, true, ui: 'desktop'),
  Opt('reader.fastTaps', 'Reader', 'Turn pages at once', SType.toggle, true, ui: 'touch',
      help: 'Double-tap then zooms only where a tap opens the menu. Off: double-tap zooms anywhere, and taps wait for it'),
  Opt('reader.volumeKeys', 'Reader', 'Volume buttons', SType.choice, 'off', ui: 'touch',
      choices: {'off': 'Change the volume', 'down': 'Turn pages, down = next', 'up': 'Turn pages, up = next'}),
  Opt('reader.keepAwake', 'Reader', 'Keep the screen on', SType.toggle, true, ui: 'touch'),
  Opt('reader.orientation', 'Reader', 'Rotation', SType.choice, 'auto', ui: 'touch',
      choices: {'auto': 'Follow system', 'portrait': 'Portrait', 'landscape': 'Landscape'}),
  Opt('reader.autoSeconds', 'Reader', 'Auto-advance speed, seconds', SType.slider, 5.0, min: 1, max: 60, divisions: 59),
  Opt('browse.sort', 'Browse', 'Sort sources by', SType.choice, 'name',
      choices: {'name': 'Name', 'recent': 'Last opened', 'most': 'Most opened'}, help: 'Pinned sources stay first, in your order'),
  Opt('browse.recent', 'Browse', 'Recently opened sources at the top', SType.slider, 3.0, min: 0, max: 10, divisions: 10,
      help: 'How many; 0 leaves them in the list. Remembered only while Privacy › Keep reading history is on'),
  Opt('browse.feeds', 'Feeds', 'Where feeds go', SType.choice, 'section',
      choices: {'section': 'Their own section', 'tabs': 'Tabs in Browse'},
      help: 'Own section: add Feeds in Navigation, or leave it out to turn feeds off'),
  Opt('browse.sources', 'Feeds', 'Sources tab', SType.choice, 'first',
      choices: {'first': 'First', 'last': 'After my feeds', 'off': 'Hidden'},
      help: 'With feeds as tabs in Browse: the list of installed sites'),
  Opt('dl.addToLibrary', 'Library', 'Downloading also adds to the library', SType.choice, 'never',
      choices: {'never': 'Never', 'ask': 'Offer it each time', 'always': 'Always'},
      help: 'Downloads are always in Downloads › Saved. The library holds what you add to it'),
  Opt('lib.askCategory', 'Library', 'Ask for categories when adding a title', SType.toggle, true,
      help: 'Only once you have made categories. Off: titles go to All'),
  Opt('upd.every', 'Library', 'Check for new chapters', SType.choice, '24', choices: {
    'off': 'Only when I ask',
    'start': 'Every time Hon starts',
    '6': 'Every 6 hours',
    '24': 'Once a day',
    '168': 'Once a week',
  }, help: 'Series in categories that are checked (see each category). Only your library is checked'),
  Opt('upd.downloaded', 'Library', 'Check downloaded series too', SType.toggle, false,
      help: 'Downloaded series not in the library join All on the next check. Ones you removed keeping the files stay out'),
  Opt('lib.count', 'Library', 'Show how many titles there are', SType.toggle, false, help: 'Under the title'),
  Opt('lib.tabCounts', 'Library', 'Show how many titles each tab holds', SType.toggle, false),
  Opt('lib.swipe', 'Library', 'Swipe between categories', SType.toggle, true, help: 'Touch interface', ui: 'touch'),
  Opt('lib.openOn', 'Library', 'Library opens on', SType.choice, 'last',
      choices: {'last': 'The category I left it on', 'all': 'All'}),
  Opt('search.source', 'Search', 'Default source', SType.choice, '', open: true,
      choices: {'': 'The one I searched last'}, help: 'Where new searches go. You can still switch in Search'),
  Opt('search.panel', 'Search', 'Show the filter panel', SType.toggle, true, help: 'Desktop interface', ui: 'desktop'),
  Opt('search.auto', 'Search', 'Apply filters as you change them', SType.toggle, true, help: 'Off: use the Apply filters button'),
  Opt('search.panelWidth', 'Search', 'Filter panel width', SType.slider, 320.0, min: 260, max: 520, divisions: 26, ui: 'desktop'),
  Opt('search.suggest', 'Search', 'Tag suggestions while typing', SType.toggle, true,
      help: 'Sends what you type to the source to look up tags'),
  Opt('search.history', 'Search', 'Remember recent searches', SType.toggle, true),
  Opt('search.historyMax', 'Search', 'Recent searches to keep', SType.slider, 30.0, min: 5, max: 200, divisions: 39),
  Opt('bl.enabled', 'Filter behavior', 'Use my filters', SType.toggle, true,
      help: 'Master switch. The app ships with no rules at all'),
  Opt('bl.browse', 'Filter behavior', 'Apply while browsing', SType.toggle, true),
  Opt('bl.favorites', 'Filter behavior', 'Apply to favorites', SType.toggle, false),
  Opt('bl.library', 'Filter behavior', 'Apply to my library', SType.toggle, false),
  Opt('bl.downloads', 'Filter behavior', 'Skip hidden galleries in bulk downloads', SType.toggle, false),
  Opt('bl.showCount', 'Filter behavior', 'Show how many were hidden', SType.toggle, true),
  Opt('bl.blur', 'Filter behavior', 'Blur strength', SType.slider, 14.0, min: 2, max: 40, divisions: 38),
  Opt('bl.dim', 'Filter behavior', 'Dimmed opacity', SType.slider, .3, min: .05, max: .9, divisions: 17),
  Opt('bl.account', 'Filter behavior', 'Blacklists of my site accounts', SType.choice, 'ignore',
      help: 'Galleries a source marks as blacklisted by your account there', choices: {
    'ignore': 'Ignore', 'hide': 'Hide', 'blur': 'Blur', 'dim': 'Dim',
  }),
  Opt('dl.dir', 'Downloads', 'Library folder', SType.text, '', help: 'Empty = default app folder'),
  Opt('dl.format', 'Downloads', 'Save as', SType.choice, 'folder',
      choices: {'folder': 'Folder of images', 'cbz': 'CBZ archive'}),
  Opt('dl.inCache', 'Downloads', 'Fill CBZ downloads in the cache', SType.toggle, true,
      help: 'Pages wait in the app cache until the archive is packed, so the library folder only shows finished CBZ files. Off: they fill a folder beside it'),
  Opt('dl.folder', 'Downloads', 'Folder template', SType.text, '{source}/{title} [{id}]',
      help: '{source} {id} {title} {title_alt} {artist} {group} {language} {category} {uploader} {parody} {pages} {date}'),
  Opt('dl.chapter', 'Downloads', 'Chapter folder template', SType.text, '{number} {chapter}',
      help: 'Inside the series folder. {number} {chapter} {id}'),
  Opt('dl.file', 'Downloads', 'Page file template', SType.text, '{page}',
      help: '{page} is zero-padded and always required; {id} is also available'),
  Opt('dl.galleries', 'Downloads', 'Galleries at once', SType.slider, 2.0, min: 1, max: 8, divisions: 7),
  Opt('dl.pages', 'Downloads', 'Pages at once per gallery', SType.slider, 3.0, min: 1, max: 10, divisions: 9),
  Opt('dl.retries', 'Downloads', 'Retries per page', SType.slider, 3.0, min: 0, max: 10, divisions: 10),
  Opt('dl.original', 'Downloads', 'Original images', SType.toggle, false,
      help: 'When the source offers them. Some sites need an account or count them against a quota'),
  Opt('dl.seriesCover', 'Downloads', "Save a series' cover", SType.toggle, true,
      help: "The site's cover, as cover.jpg in the series folder. Off: series without one show their first chapter's first page"),
  Opt('dl.nomedia', 'Downloads', 'Hide downloads from gallery apps', SType.toggle, true,
      help: 'A .nomedia file in the library folder keeps photo and gallery apps from listing downloaded pages. Hon still reads them'),
  Opt('dl.autoResume', 'Downloads', 'Resume unfinished downloads on start', SType.toggle, true),
  Opt('dl.listFirst', 'Downloads', 'Find every favorite before downloading', SType.toggle, true,
      help: 'Faster in total: downloads don\'t compete with the list for the site\'s request limit. Off: downloads start as favorites are found'),
  Opt('dl.syncFavs', 'Downloads', 'Download new favorites on start', SType.toggle, false,
      help: 'From every source you are signed in to, with the new chapters of series'),
  Opt('net.autoPages', 'Network', 'Pages loaded without scrolling', SType.slider, 5.0, min: 1, max: 20, divisions: 19,
      help: 'Automatic loads stop here until you scroll, to save site requests'),
  Opt('net.proxy', 'Network', 'HTTP proxy', SType.text, '', help: 'host:port. Empty = system environment'),
  Opt('net.cronet', 'Network', 'Connect through Chrome’s network code (Android)', SType.toggle, true, ui: 'touch',
      help: 'Android’s Cronet, as Chrome connects. Some sites turn away Hon’s own connections and not Chrome’s. '
          'Not used with a proxy'),
  Opt('net.browser', 'Network', 'Browser Hon passes as', SType.choice, '',
      choices: {...browserChoices, 'reroll': 'Another, at random'},
      help: 'What sites are told Hon is (its User-Agent). Each install draws its own, so sites can’t block Hon by one name; '
          'its version keeps up with that browser’s releases'),
  Opt('net.ua', 'Network', 'User-Agent for downloads and repos', SType.text, '',
      help: 'Empty = the browser above'),
  Opt('ext.updates', 'Extensions', 'Extension updates', SType.choice, 'auto', choices: {
    'auto': 'Install automatically',
    'notify': 'Only tell me',
    'off': "Don't check",
  }, help: 'Hon looks at the repos you added when it starts and every few hours. Only the repo list is fetched; '
      'nothing about you is sent'),
  Opt('ext.ua', 'Network', 'User-Agent for extensions', SType.text, '',
      help: 'What extensions tell sites they are. Empty = the browser above'),
  Opt('ext.browserCheck', 'Network', 'Pass browser checks', SType.toggle, true,
      help: 'When a site asks to check the browser first (Cloudflare), Hon passes it in a page you don\'t see, '
          'and keeps that cookie for the extension. Off: such sites fail with an error'),
  Opt('ext.checkShow', 'Network', 'When a check needs you', SType.choice, 'inline',
      choices: {'inline': 'Say so, with a button to open it', 'open': 'Open it right away'},
      help: 'Some checks want a person to answer them (a captcha), more often over a VPN. '
          'Hon tries out of sight first either way'),
  Opt('net.timeout', 'Network', 'Timeout, seconds', SType.slider, 30.0, min: 5, max: 120, divisions: 23),
  Opt('net.cacheMb', 'Network', 'Image cache, MB', SType.slider, 500.0, min: 0, max: 4000, divisions: 40,
      help: '0 disables the disk cache'),
  Opt('priv.history', 'Privacy', 'Keep reading history', SType.toggle, true),
  Opt('update.mode', 'Hon updates', 'New versions', SType.choice, 'auto', choices: {
    'auto': 'Install automatically',
    'ask': 'Ask before installing',
    'notify': 'Only tell me',
    'off': "Don't check",
  }, help: 'Automatically: installed when you close Hon (Android: when you leave it). '
      'Nothing about you or your library is sent'),
  Opt('update.every', 'Hon updates', 'Look for new versions', SType.choice, '24',
      choices: {'0': 'Every time Hon starts', '24': 'Once a day', '168': 'Once a week'}),
  Opt('update.metered', 'Hon updates', 'Download updates on mobile data', SType.toggle, false,
      help: 'Off: wait for Wi-Fi. Checking for a new version always works'),
  Opt('update.url', 'Hon updates', 'Update address', SType.text, defaultUpdateUrl,
      help: 'Where new versions come from: a web address, or a folder with the files of a release. '
          'Updates are only installed when signed by the Hon developers, so a mirror cannot change them'),
  Opt('about.whatsNew', 'About', "Show what's new after an update", SType.toggle, true,
      help: 'Once per update, listing the changes since the version you had'),
  Opt('about.internal', 'About', 'Show developer notes in the changelog', SType.toggle, false,
      help: 'Changes that only matter to people working on the app'),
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

/// As chords: `Ctrl+Shift+B`, `F5`, `D`.
const defaultKeys = <String, List<String>>{
  'next': ['Arrow Right', 'Space', 'Page Down', 'D'],
  'prev': ['Arrow Left', 'Page Up', 'A'],
  'first': ['Home'],
  'last': ['End'],
  'menu': ['M', 'Enter'],
  'auto': ['P'],
  'mode': ['R'],
  'fullscreen': ['F'],
  'close': ['Escape'],
  'app.search': ['Ctrl+K', 'Ctrl+F'],
  'app.back': ['Alt+Arrow Left'],
  'app.refresh': ['F5', 'Ctrl+R'],
  'app.sidebar': ['Ctrl+B'],
  'app.fullscreen': ['F11'],
  'app.settings': ['Ctrl+,'],
  'app.blacklist': ['Ctrl+Shift+B'],
  'app.selectAll': ['Ctrl+A'],
  'app.zoomIn': ['Ctrl+=', 'Ctrl++'],
  'app.zoomOut': ['Ctrl+-'],
};

class Settings extends ChangeNotifier with Generation {
  final JsonFile? _file;
  Map<String, dynamic> _v = {};
  Settings([this._file]);

  /// Where settings.json lives; null in memory.
  File? get file => _file?.file;

  Future<void> load() async {
    final j = await _file?.read();
    if (j is Map<String, dynamic>) _v = j;
    // Older versions stored values even when they were the default.
    _v.removeWhere((k, v) => _byKey[k] != null && v == _byKey[k]!.def);
    _cacheRules = null;
  }

  Future<void> flush() async => _file?.flush();

  dynamic raw(String k) => _v[k];
  // The browser drawn for this install is its default: no reset arrow, and a reset goes back to it.
  bool isDefault(String k) => k == 'net.browser' ? s(k) == _v['net.drawn'] : !_v.containsKey(k);

  Object _get(String k) {
    final d = _byKey[k]!.def, v = _v[k];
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

  /// Setting the default removes the key, so it follows the default if a later version changes it.
  void set(String k, Object? v) {
    final def = _byKey[k]?.def;
    if (v == null || v == def) { // num compares by value: 200 == 200.0
      _v.remove(k);
    } else {
      _v[k] = v;
    }
    _changed();
  }

  void resetGroup(String g) {
    for (final o in options.where((o) => o.group == g)) {
      _v.remove(o.key);
    }
    _changed();
  }

  void resetAll() {
    _v = {};
    _changed();
  }

  void _changed() {
    _cacheRules = null;
    _file?.schedule(() => _v);
    notifyListeners();
  }

  /// Never includes a proxy login (user:pass@host).
  Map<String, dynamic> export() => {
        for (final e in _v.entries)
          e.key: e.key == 'net.proxy' ? '${e.value}'.replaceFirst(RegExp(r'^.*@'), '') : e.value
      };
  void import(Map<String, dynamic> m) {
    _v = Map.of(m);
    _changed();
  }

  List<BlRule>? _cacheRules;
  List<BlRule> get rules => _cacheRules ??= [
        for (final r in (_v['rules'] as List? ?? [])) if (r is Map) BlRule.fromJson(r)
      ];
  set rules(List<BlRule> r) => set('rules', [for (final x in r) x.toJson()]);

  Set<String> get disabledLists => (_v['disabledLists'] as List? ?? []).cast<String>().toSet();
  set disabledLists(Set<String> s) => set('disabledLists', s.toList());

  List<String> get lists => {'Default', for (final r in rules) r.list}.toList();

  Verdict verdict(dynamic g, String where) {
    if (where == 'none' || !b('bl.enabled') || !b('bl.$where')) return const Verdict();
    final v = judge(g, rules, disabledLists);
    if (v.action == null && v.rule == null && g.accountBlacklisted) {
      final a = s('bl.account');
      if (a != 'ignore') return Verdict(BlAction.values.byName(a));
    }
    return v;
  }

  List<String> get nav {
    final saved = (_v['nav'] as List?)?.cast<String>();
    final l = saved?.where(allSections.contains).toSet().toList() ?? [...defaultNav];
    if (saved != null) {
      final was = (_v['navVersion'] as num?)?.toInt() ?? 1;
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
    _v['navVersion'] = _navVersion;
    set('nav', l);
  }

  List<FeedTab> get tabs {
    return [for (final t in (_v['tabs'] as List? ?? [])) if (t is Map) FeedTab.fromJson(t)];
  }

  set tabs(List<FeedTab> t) => set('tabs', [for (final x in t) x.toJson()]);

  List<FeedTab> get saved =>
      [for (final t in (_v['savedSearches'] as List? ?? [])) if (t is Map) FeedTab.fromJson(t)];
  set saved(List<FeedTab> t) => set('savedSearches', [for (final x in t) x.toJson()]);

  List<FeedTab> get recent =>
      [for (final t in (_v['recentSearches'] as List? ?? [])) if (t is Map) FeedTab.fromJson(t)];
  set recent(List<FeedTab> t) => set('recentSearches', [for (final x in t) x.toJson()]);

  /// Whether the user was told downloads left the library.
  bool get downloadsMoved => _v['lib.downloadsMoved'] == true;
  set downloadsMoved(bool v) => set('lib.downloadsMoved', v ? true : null);

  String? get libraryTab => _v['lib.lastTab'] as String?;
  set libraryTab(String? id) => set('lib.lastTab', id);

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
    final drawn = _v['net.drawn'] as String?;
    if (_v['net.browser'] != 'reroll' && browserChoices.containsKey(drawn)) {
      set('net.browser', drawn);
      return;
    }
    final pick = pickBrowser(not: before ?? drawn);
    _v['net.drawn'] = pick;
    set('net.browser', pick);
  }

  /// Pinned to the top of Browse › Sources, in order.
  List<String> get pinnedSources => [...?(_v['browse.pinned'] as List?)?.whereType<String>()];
  set pinnedSources(List<String> ids) => set('browse.pinned', ids.isEmpty ? null : ids);

  /// Browse lists only sources in these languages (and those that name none). Empty: all.
  List<String> get browseLanguages => [...?(_v['browse.languages'] as List?)?.whereType<String>()];
  set browseLanguages(List<String> codes) => set('browse.languages', codes.isEmpty ? null : codes);

  /// When each source was last opened, and how often: id → [epoch ms, count].
  Map<String, ({DateTime last, int count})> get sourceUse => {
        for (final MapEntry(:key, :value) in ((_v['browse.used'] as Map?) ?? const {}).entries)
          if (key is String && value is List && value.length == 2 && value[0] is int && value[1] is int)
            key: (last: DateTime.fromMillisecondsSinceEpoch(value[0] as int), count: value[1] as int),
      };
  void openedSource(String id) {
    final m = {for (final MapEntry(:key, :value) in sourceUse.entries) key: [value.last.millisecondsSinceEpoch, value.count]};
    m[id] = [DateTime.now().millisecondsSinceEpoch, (m[id]?[1] ?? 0) + 1];
    set('browse.used', m);
  }

  /// Adding to the library also adds to the account's favorites on these.
  Set<String> get mirrorFavorites => {...?(_v['lib.mirror'] as List?)?.whereType<String>()};
  set mirrorFavorites(Set<String> ids) => set('lib.mirror', ids.isEmpty ? null : ids.toList());

  List<String> keysFor(String action) =>
      ((_v['keys'] as Map?)?[action] as List?)?.cast<String>() ?? defaultKeys[action]!;
  void setKeys(String action, List<String>? k) {
    final m = Map<String, dynamic>.from(_v['keys'] as Map? ?? {});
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
