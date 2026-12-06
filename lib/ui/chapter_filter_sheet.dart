import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/chapter_filter.dart';
import '../core/models.dart';
import 'chapters.dart';
import 'desktop.dart';

/// A series' chapter filter: languages, groups, read and saved state, one copy per chapter.
/// Changes apply as they are made, so the list behind shows the result.
Future<void> editChapterFilter(BuildContext context, Gallery series) {
  final w = ChapterFilterPanel(series);
  return isDesktop(context)
      ? showDialog<void>(
          context: context,
          builder: (_) => Dialog(
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760), child: w)))
      : showPanel<void>(context, heightFactor: .85, handle: true, builder: (_) => w);
}

/// Every chapter, whatever the defaults say.
void showAllChapters(Gallery series) {
  const none = ChapterFilter();
  app.settings.setChapterFilter(series.key, app.settings.defaultChapterFilter == none ? null : none);
}

const _languageNames = {
  'en': 'English', 'es': 'Spanish', 'es-la': 'Spanish (Latin America)', 'pt': 'Portuguese', 'pt-br': 'Portuguese (Brazil)',
  'fr': 'French', 'de': 'German', 'it': 'Italian', 'ca': 'Catalan', 'ru': 'Russian', 'uk': 'Ukrainian', 'pl': 'Polish',
  'tr': 'Turkish', 'ar': 'Arabic', 'fa': 'Persian', 'he': 'Hebrew', 'hi': 'Hindi', 'bn': 'Bengali', 'id': 'Indonesian',
  'ms': 'Malay', 'th': 'Thai', 'vi': 'Vietnamese', 'tl': 'Filipino', 'fil': 'Filipino', 'ja': 'Japanese', 'ko': 'Korean',
  'zh': 'Chinese', 'zh-hk': 'Chinese (Hong Kong)', 'zh-cn': 'Chinese (Simplified)', 'zh-tw': 'Chinese (Traditional)',
  'nl': 'Dutch', 'sv': 'Swedish', 'no': 'Norwegian', 'da': 'Danish', 'fi': 'Finnish', 'cs': 'Czech', 'sk': 'Slovak',
  'hu': 'Hungarian', 'ro': 'Romanian', 'bg': 'Bulgarian', 'el': 'Greek', 'sr': 'Serbian', 'hr': 'Croatian', 'lt': 'Lithuanian',
  'mn': 'Mongolian', 'my': 'Burmese', 'kk': 'Kazakh', 'ta': 'Tamil', 'ne': 'Nepali', 'eo': 'Esperanto', 'la': 'Latin',
};

String languageName(String code) => _languageNames[code] ?? code.toUpperCase();

class ChapterFilterPanel extends StatelessWidget {
  final Gallery series;
  const ChapterFilterPanel(this.series, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.settings, app.library, app.history]),
        builder: (context, _) {
          final s = app.settings, key = series.key;
          final f = s.chapterFilterFor(key), own = s.hasChapterFilter(key);
          final all = chaptersOf(series), shown = shownChapters(series).length;
          final p = Palette(context), text = Theme.of(context).textTheme;
          final languages = <String, int>{}, groups = <String, int>{};
          for (final e in all) {
            if (e.chapter.language.isNotEmpty) languages.update(e.chapter.language, (n) => n + 1, ifAbsent: () => 1);
            groups.update(groupKey(e.chapter), (n) => n + 1, ifAbsent: () => 1);
          }
          List<String> byCount(Map<String, int> m) => m.keys.toList()..sort((a, b) => m[b]!.compareTo(m[a]!));
          void set(ChapterFilter n) => s.setChapterFilter(key, n == s.defaultChapterFilter ? null : n);

          Widget choice(String title, String value, Map<String, String> choices, ChapterFilter Function(String) apply) => Builder(
                builder: (c) => FieldRow(
                  title: title,
                  small: true,
                  control: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(choices[value]!, style: TextStyle(color: p.muted)),
                    Icon(Icons.arrow_drop_down, color: p.muted),
                  ]),
                  onTap: () => showActions(c, [
                    MenuAct.header(title),
                    for (final e in choices.entries) MenuAct(e.value, () => set(apply(e.key)), checked: value == e.key),
                  ]),
                ),
              );

          final langs = byCount(languages);
          final groupList = byCount(groups);
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 12, 4),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Filter chapters', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(shown == all.length ? 'Showing all ${all.length}' : 'Showing $shown of ${all.length}',
                        style: text.bodySmall?.copyWith(color: p.muted)),
                  ]),
                ),
                TextButton(
                  onPressed: f.active ? () => showAllChapters(series) : null,
                  child: const Text('Show all'),
                ),
                if (own)
                  TextButton(
                    onPressed: () => s.setChapterFilter(key, null),
                    child: const Text('Use defaults'),
                  ),
              ]),
            ),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
                Section(
                  title: 'Show',
                  children: [
                    choice('Read', f.read, const {'all': 'All', 'unread': 'Unread only', 'read': 'Read only'}, (v) => f.copyWith(read: v)),
                    choice('Downloaded', f.saved, const {'all': 'All', 'saved': 'Downloaded only', 'missing': 'Not downloaded'},
                        (v) => f.copyWith(saved: v)),
                    FieldRow(
                      title: 'One copy of each chapter',
                      help: 'When several groups have the same chapter: a preferred group, then one you downloaded, '
                          'then the group with most chapters, then the newest',
                      small: true,
                      control: AppSwitch(value: f.onePerNumber, onChanged: (v) => set(f.copyWith(onePerNumber: v))),
                    ),
                  ],
                ),
                if (langs.length > 1 || f.languages.isNotEmpty)
                  Section(
                    title: 'Languages',
                    help: 'Tap a language to show only it, again to show all',
                    children: [
                      for (final l in langs)
                        FieldRow(
                          title: languageName(l),
                          help: '${languages[l]} ${languages[l] == 1 ? 'chapter' : 'chapters'}',
                          small: true,
                          onTap: () => set(f.copyWith(languages: f.languages.length == 1 && f.languages.contains(l) ? {} : {l})),
                          control: AppSwitch(
                            value: f.languages.isEmpty || f.languages.contains(l),
                            onChanged: (on) {
                              final now = f.languages.isEmpty ? {...langs} : {...f.languages};
                              on ? now.add(l) : now.remove(l);
                              // Every one ticked is the same as none: new languages show up too.
                              set(f.copyWith(languages: langs.every(now.contains) ? {} : now));
                            },
                          ),
                        ),
                    ],
                  ),
                if (groupList.length > 1)
                  Section(
                    title: 'Groups',
                    help: f.onePerNumber ? 'The star marks groups to prefer' : null,
                    children: [
                      for (final g in groupList)
                        FieldRow(
                          title: g.isEmpty ? 'No group' : g,
                          help: '${groups[g]} ${groups[g] == 1 ? 'chapter' : 'chapters'}',
                          small: true,
                          control: Row(mainAxisSize: MainAxisSize.min, children: [
                            if (f.onePerNumber)
                              IconButton(
                                tooltip: f.preferred.contains(g) ? 'Preferred' : 'Prefer this group',
                                icon: Icon(f.preferred.contains(g) ? Icons.star : Icons.star_border,
                                    color: f.preferred.contains(g) ? p.s.primary : p.muted),
                                onPressed: () => set(f.copyWith(
                                    preferred: f.preferred.contains(g) ? ({...f.preferred}..remove(g)) : {...f.preferred, g})),
                              ),
                            AppSwitch(
                              value: !f.hiddenGroups.contains(g),
                              onChanged: (on) => set(f.copyWith(hiddenGroups: on ? ({...f.hiddenGroups}..remove(g)) : {...f.hiddenGroups, g})),
                            ),
                          ]),
                        ),
                    ],
                  ),
              ]),
            ),
          ]);
        },
      );
}
