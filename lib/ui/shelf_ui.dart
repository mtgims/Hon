import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/shelf.dart';
import '../core/l10n.dart';
import '../core/work.dart';
import '../sources/source.dart';
import 'kit/kit.dart';
import 'gallery_card.dart';
import 'tokens.dart';
import 'widgets.dart';

/// Null when cancelled. Empty is fine: the title is in All.
Future<List<String>?> pickCategories(BuildContext context, {List<String> initial = const [], String? title}) {
  final heading = title ?? tr('Add to library');
  final picked = {...initial};
  Widget list(BuildContext c, StateSetter set) => Column(mainAxisSize: MainAxisSize.min, children: [
        for (final cat in app.shelf.categories)
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: picked.contains(cat.id),
            title: Text(cat.name, textAlign: TextAlign.start),
            onChanged: (on) => set(() => on == true ? picked.add(cat.id) : picked.remove(cat.id)),
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            icon: const Icon(Icons.add, size: 18),
            label: Text(tr('New category')),
            onPressed: () async {
              final name = await promptText(c, tr('New category'), ok: tr('Create'));
              if (name == null || name.trim().isEmpty) return;
              final cat = app.shelf.addCategory(name);
              set(() => picked.add(cat.id));
            },
          ),
        ),
      ]);
  return showDialog<List<String>>(
    context: context,
    animationStyle: Motion.popup,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => iosStyle(c)
          ? IosAlert(title: heading, ok: tr('Done'), content: list(c, set), onOk: () => Navigator.pop(c, picked.toList()))
          : AlertDialog(
              title: Text(heading),
              content: SizedBox(width: 360, child: SingleChildScrollView(child: list(c, set))),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Cancel'))),
                FilledButton(onPressed: () => Navigator.pop(c, picked.toList()), child: Text(tr('Done'))),
              ],
            ),
    ),
  );
}

/// Asks for categories when the user has some and wants to be asked. Without [tell] no message says
/// it's done: the button pressed shows it, and a message would cover the ones beside it.
Future<void> addToLibrary(BuildContext context, List<Gallery> gs, {bool tell = true}) async {
  List<String>? cats;
  if (app.shelf.categories.isNotEmpty && app.settings.b('lib.askCategory')) {
    cats = await pickCategories(context);
    if (cats == null) return;
  }
  app.shelf.addAll(gs, categories: cats);
  if (tell && context.mounted) toast(context, plural(gs.length, 'Added to library', 'Added {n} to library'));
  if (context.mounted) await _favoriteOnSite(context, gs);
}

/// On the sources the user chose to mirror favorites to.
Future<void> _favoriteOnSite(BuildContext context, List<Gallery> gs) async {
  final mirror = app.settings.mirrorFavorites;
  final bySource = <Source, List<Gallery>>{};
  for (final g in gs) {
    final s = app.sources[g.source];
    if (s != null && mirror.contains(s.id) && s.canEditFavorites && s.signedIn && s.isFavorite(g) != true) (bySource[s] ??= []).add(g);
  }
  for (final MapEntry(key: s, value: l) in bySource.entries) {
    if (!context.mounted) return;
    final folder = await pickFavoriteFolder(context, s);
    if (folder == null) continue;
    try {
      for (final g in l) {
        await s.setFavorite(g, true, folder: folder);
      }
    } catch (e) {
      if (context.mounted) toast(context, '${s.name}: $e');
    }
  }
}

Future<void> changeCategories(BuildContext context, List<Gallery> gs) async {
  final keys = [for (final g in gs) g.seriesKey];
  final shared = [
    for (final c in app.shelf.categories)
      if (keys.every((k) => app.shelf[k]?.categories.contains(c.id) ?? false)) c.id,
  ];
  final cats = await pickCategories(context, initial: shared, title: tr('Categories'));
  if (cats == null) return;
  app.shelf.addAll(gs);
  app.shelf.setCategories(keys, cats);
}

/// For [g]'s series, or [g] itself.
LibraryItem? savedFor(Gallery g) => app.library.byKey[g.seriesKey] ?? app.chapters.savedSeries(g.key) ?? app.library.byKey[g.key];

/// Downloaded ones ask whether their files go too; kept files stay in All as downloads.
/// [context] is the tapped control's, for the menu.
Future<void> removeFromLibrary(BuildContext context, List<Gallery> gs) async {
  final saved = [for (final g in gs) if (savedFor(g) case final it? when !it.linked) it];
  var delete = false;
  if (saved.isNotEmpty) {
    bool? choice;
    await showActions(context, [
      MenuAct.header(tr('Also delete the files?')),
      MenuAct(tr('Remove, keep the files'), () => choice = false, icon: Icons.bookmark_remove_outlined),
      MenuAct(tr('Remove and delete the files'), () => choice = true, icon: Icons.delete_outline, danger: true),
    ]);
    if (choice == null) return;
    delete = choice!;
  }
  final kept = {for (final it in saved) if (!delete) it.gallery.seriesKey};
  final removed = [for (final g in gs) ?app.shelf.remove(g.seriesKey, filesKept: kept.contains(g.seriesKey))];
  if (delete) {
    for (final it in saved) {
      try {
        await app.deleteFiles(it);
      } catch (err) {
        if (context.mounted) toast(context, tr('Could not delete {title}: {error}', {'title': it.gallery.title, 'error': err}));
        return;
      }
    }
  }
  if (!context.mounted) return;
  if (delete) {
    toast(context, tr('Removed and deleted'));
  } else if (removed.isNotEmpty) {
    toast(context, plural(removed.length, 'Removed from library', 'Removed {n} from library'), undo: () {
      for (final e in removed) {
        app.shelf.restore(e);
      }
    });
  }
}

Future<void> newCategory(BuildContext context) async {
  final name = await promptText(context, tr('New category'), ok: tr('Create'));
  if (name != null && name.trim().isNotEmpty) app.shelf.addCategory(name);
}

Future<void> renameCategory(BuildContext context, ShelfCategory c) async {
  final name = await promptText(context, tr('Rename category'), initial: c.name, ok: tr('Rename'));
  if (name != null && name.trim().isNotEmpty) app.shelf.renameCategory(c.id, name);
}

Future<void> deleteCategory(BuildContext context, ShelfCategory c) async {
  if (await confirm(context, tr('Delete “{name}”?', {'name': c.name}), tr('Its titles stay in the library.'), ok: tr('Delete'), danger: true)) {
    app.shelf.deleteCategory(c.id);
  }
}

List<MenuAct> libraryActions(BuildContext context, Gallery g) => app.shelf.contains(g)
    ? [
        if (app.shelf.categories.isNotEmpty) MenuAct(tr('Change categories…'), () => changeCategories(context, [g]), icon: Icons.label_outline),
        MenuAct(tr('Remove from library'), () => removeFromLibrary(context, [g]), icon: Icons.bookmark),
      ]
    : [MenuAct(tr('Add to library'), () => addToLibrary(context, [g]), icon: Icons.bookmark_add_outlined)];

List<Source> favoriteSources() => [for (final s in app.sources.values) if (s.hasFavorites && s.signedIn) s];

/// Once, or pulled again on every start.
Future<void> importFavoritesDialog(BuildContext context, {Source? from, String folder = '', ShelfCategory? into}) async {
  final sources = favoriteSources();
  if (sources.isEmpty) return toast(context, tr('Sign in to a site with favorites first (Extensions)'));
  var src = from ?? sources.first, fold = folder, target = into?.id ?? (app.shelf.categories.isEmpty ? '+' : app.shelf.categories.first.id);
  var keep = false, running = false, closed = false;
  final stop = Stop();
  var seen = 0, added = 0;
  String error = '';
  final folders = <String, Future<List<FavoriteFolder>>>{};
  Future<List<FavoriteFolder>> foldersOf(Source s) =>
      folders[s.id] ??= s.hasFavoriteFolders ? s.favoriteFolders().catchError((_) => <FavoriteFolder>[]) : Future.value(const <FavoriteFolder>[]);

  await showDialog<void>(
    animationStyle: Motion.popup,
    context: context,
    barrierDismissible: false,
    builder: (c) => StatefulBuilder(builder: (c, set) {
      void update(void Function() f) => closed ? null : set(f);
      Future<void> run() async {
        update(() {
          running = true;
          error = '';
        });
        var id = target;
        if (id == '+') id = app.shelf.addCategory(tr('{site} favorites', {'site': src.name})).id;
        final cat = app.shelf.category(id)!;
        cat.imports.removeWhere((i) => i.source == src.id && i.folder == fold);
        if (keep) cat.imports.add(ShelfImport(src.id, folder: fold, keep: true));
        app.shelf.categoryChanged(cat);
        try {
          final r = await app.shelf.importFavorites(src, id,
              folder: fold, stop: stop, onProgress: (s, a) => update(() => (seen, added) = (s, a)));
          if (closed) return;
          closed = true;
          if (c.mounted) Navigator.pop(c);
          if (context.mounted) toast(context, tr('Added {added} of {n} favorites to {category}', {'added': r.added, 'n': r.seen, 'category': cat.name}));
        } catch (e) {
          update(() {
            running = false;
            error = '$e';
          });
        }
      }

      final cats = [app.shelf.all, ...app.shelf.categories];
      Widget row(String label, Widget field) => Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(children: [SizedBox(width: 90, child: Text(label)), Expanded(child: field)]),
          );
      return AlertDialog(
        title: Text(tr('Import favorites')),
        content: SizedBox(
          width: 420,
          child: running
              ? Column(mainAxisSize: MainAxisSize.min, children: [
                  const ProgressBar(),
                  const SizedBox(height: 16),
                  Text(tr('{n} found, {added} added', {'n': seen, 'added': added})),
                ])
              : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  row(
                      tr('From'),
                      DropdownButton<String>(
                        isExpanded: true,
                        value: src.id,
                        items: [for (final s in sources) DropdownMenuItem(value: s.id, child: Text(s.name))],
                        onChanged: (v) => update(() {
                          src = sources.firstWhere((s) => s.id == v);
                          fold = '';
                        }),
                      )),
                  if (src.hasFavoriteFolders)
                    FutureBuilder<List<FavoriteFolder>>(
                      future: foldersOf(src),
                      builder: (_, f) => row(
                          tr('Folder'),
                          DropdownButton<String>(
                            isExpanded: true,
                            value: (f.data ?? const []).any((x) => x.id == fold) ? fold : '',
                            items: [
                              DropdownMenuItem(value: '', child: Text(tr('All folders'))),
                              for (final x in f.data ?? const <FavoriteFolder>[]) DropdownMenuItem(value: x.id, child: Text(x.name)),
                            ],
                            onChanged: (v) => update(() => fold = v ?? ''),
                          )),
                    ),
                  row(
                      tr('Into'),
                      DropdownButton<String>(
                        isExpanded: true,
                        value: target,
                        items: [
                          for (final x in cats) DropdownMenuItem(value: x.id, child: Text(x.id == Shelf.allId ? tr('All (no category)') : x.name)),
                          DropdownMenuItem(value: '+', child: Text(tr('New category: {site} favorites', {'site': src.name}))),
                        ],
                        onChanged: (v) => update(() => target = v ?? target),
                      )),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('Keep pulling new favorites')),
                    value: keep,
                    onChanged: (v) => update(() => keep = v),
                  ),
                  if (error.isNotEmpty) Text(error, style: TextStyle(color: Theme.of(c).colorScheme.error)),
                ]),
        ),
        actions: [
          TextButton(
              onPressed: () {
                stop.stop();
                closed = true;
                Navigator.pop(c);
              },
              child: Text(running ? tr('Stop') : tr('Cancel'))),
          if (!running) FilledButton(onPressed: run, child: Text(tr('Import'))),
        ],
      );
    }),
  );
}

/// Shows [message] and adds [gs] to the library too if the user chose that (`dl.addToLibrary`),
/// or offers it. Chapters count as their series.
void downloadedToLibrary(BuildContext context, List<Gallery> gs, String message) {
  final outside = {for (final g in gs) if (!app.shelf.contains(g)) g.seriesKey: g.chapter.isEmpty ? g : g.series}.values.toList();
  switch (outside.isEmpty ? 'never' : app.settings.s('dl.addToLibrary')) {
    case 'always':
      app.shelf.addAll(outside);
      toast(context, tr('{message}, and to the library', {'message': message}));
    case 'ask':
      toast(context, message, action: (tr('Add to library'), () => addToLibrary(context, outside)));
    default:
      toast(context, message);
  }
}
