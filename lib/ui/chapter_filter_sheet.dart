import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/chapter_filter.dart';
import '../core/models.dart';
import '../core/l10n.dart';
import 'chapters.dart';
import 'desktop.dart';
import 'tokens.dart';

/// Applies as it changes, so the list behind shows the result.
Future<void> editChapterFilter(BuildContext context, Gallery series) {
  final w = ChapterFilterPanel(series);
  return isDesktop(context)
      ? showDialog<void>(
          animationStyle: Motion.popup,
          context: context,
          builder: (_) => Dialog(
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760), child: w)))
      : showPanel<void>(context, heightFactor: .85, handle: true, builder: (_) => w);
}

/// Ignoring the defaults too.
void showAllChapters(Gallery series) {
  const none = ChapterFilter();
  app.settings.setChapterFilter(series.key, app.settings.defaultChapterFilter == none ? null : none);
}

Map<String, String> get _languageNames => {
  'en': tr('English'), 'es': tr('Spanish'), 'es-la': tr('Spanish (Latin America)'), 'pt': tr('Portuguese'), 'pt-br': tr('Portuguese (Brazil)'),
  'fr': tr('French'), 'de': tr('German'), 'it': tr('Italian'), 'ca': tr('Catalan'), 'ru': tr('Russian'), 'uk': tr('Ukrainian'), 'pl': tr('Polish'),
  'tr': tr('Turkish'), 'ar': tr('Arabic'), 'fa': tr('Persian'), 'he': tr('Hebrew'), 'hi': tr('Hindi'), 'bn': tr('Bengali'), 'id': tr('Indonesian'),
  'ms': tr('Malay'), 'th': tr('Thai'), 'vi': tr('Vietnamese'), 'tl': tr('Filipino'), 'fil': tr('Filipino'), 'ja': tr('Japanese'), 'ko': tr('Korean'),
  'zh': tr('Chinese'), 'zh-hk': tr('Chinese (Hong Kong)'), 'zh-cn': tr('Chinese (Simplified)'), 'zh-tw': tr('Chinese (Traditional)'),
  'nl': tr('Dutch'), 'sv': tr('Swedish'), 'no': tr('Norwegian'), 'da': tr('Danish'), 'fi': tr('Finnish'), 'cs': tr('Czech'), 'sk': tr('Slovak'),
  'hu': tr('Hungarian'), 'ro': tr('Romanian'), 'bg': tr('Bulgarian'), 'el': tr('Greek'), 'sr': tr('Serbian'), 'hr': tr('Croatian'), 'lt': tr('Lithuanian'),
  'mn': tr('Mongolian'), 'my': tr('Burmese'), 'kk': tr('Kazakh'), 'ta': tr('Tamil'), 'ne': tr('Nepali'), 'eo': tr('Esperanto'), 'la': tr('Latin'),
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
                    choiceArrow(context),
                  ]),
                  onTap: () => showActions(c, [
                    MenuAct.header(title),
                    for (final e in choices.entries) MenuAct(e.value, () => set(apply(e.key)), checked: value == e.key),
                  ]),
                ),
              );

          final langs = byCount(languages);
          final groupList = byCount(groups);
          final buttons = [
            TextButton(
              onPressed: f.active ? () => showAllChapters(series) : null,
              child: Text(tr('Show all')),
            ),
            if (own)
              TextButton(
                onPressed: () => s.setChapterFilter(key, null),
                child: Text(tr('Use defaults')),
              ),
          ];
          // iOS: the title row keeps room for the ×, the buttons go under it.
          final ios = iosStyle(context);
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 12, 4),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(tr('Filter chapters'), style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(shown == all.length ? tr('Showing all {n}', {'n': all.length}) : tr('Showing {shown} of {n}', {'shown': shown, 'n': all.length}),
                        style: text.bodySmall?.copyWith(color: p.muted)),
                  ]),
                ),
                if (ios) sheetClose(context) else ...buttons,
              ]),
            ),
            if (ios) Padding(padding: const EdgeInsets.only(left: 8), child: Wrap(children: buttons)),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
                Section(
                  title: tr('Show'),
                  children: [
                    choice(tr('Read', const {}, 'state'), f.read, {'all': tr('All'), 'unread': tr('Unread only'), 'read': tr('Read only')}, (v) => f.copyWith(read: v)),
                    choice(tr('Downloaded'), f.saved, {'all': tr('All'), 'saved': tr('Downloaded only'), 'missing': tr('Not downloaded')},
                        (v) => f.copyWith(saved: v)),
                    FieldRow(
                      title: tr('One copy of each chapter'),
                      small: true,
                      control: AppSwitch(value: f.onePerNumber, onChanged: (v) => set(f.copyWith(onePerNumber: v))),
                    ),
                  ],
                ),
                if (langs.length > 1 || f.languages.isNotEmpty)
                  Section(
                    title: tr('Languages'),
                    children: [
                      for (final l in langs)
                        FieldRow(
                          title: languageName(l),
                          help: plural(languages[l]!, '1 chapter', '{n} chapters'),
                          small: true,
                          onTap: () => set(f.copyWith(languages: f.languages.length == 1 && f.languages.contains(l) ? {} : {l})),
                          control: AppSwitch(
                            value: f.languages.isEmpty || f.languages.contains(l),
                            onChanged: (on) {
                              final now = f.languages.isEmpty ? {...langs} : {...f.languages};
                              on ? now.add(l) : now.remove(l);
                              // All ticked is the same as none, except new languages show up too.
                              set(f.copyWith(languages: langs.every(now.contains) ? {} : now));
                            },
                          ),
                        ),
                    ],
                  ),
                if (groupList.length > 1)
                  Section(
                    title: tr('Groups'),
                    help: f.onePerNumber ? tr('The star marks groups to prefer') : null,
                    children: [
                      for (final g in groupList)
                        FieldRow(
                          title: g.isEmpty ? tr('No group') : g,
                          help: plural(groups[g]!, '1 chapter', '{n} chapters'),
                          small: true,
                          control: Row(mainAxisSize: MainAxisSize.min, children: [
                            if (f.onePerNumber)
                              IconButton(
                                tooltip: f.preferred.contains(g) ? tr('Preferred') : tr('Prefer this group'),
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
