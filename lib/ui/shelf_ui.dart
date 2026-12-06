import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/shelf.dart';
import 'chapters.dart';
import 'desktop.dart';
import 'widgets.dart';

/// Categories picked for a title; null when cancelled. Empty is fine: the title is in All.
Future<List<String>?> pickCategories(BuildContext context, {List<String> initial = const [], String title = 'Add to library'}) {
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
            label: const Text('New category'),
            onPressed: () async {
              final name = await promptText(c, 'New category');
              if (name == null || name.trim().isEmpty) return;
              final cat = app.shelf.addCategory(name);
              set(() => picked.add(cat.id));
            },
          ),
        ),
      ]);
  return showDialog<List<String>>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => iosStyle(c)
          ? IosAlert(title: title, ok: 'Done', content: list(c, set), onOk: () => Navigator.pop(c, picked.toList()))
          : AlertDialog(
              title: Text(title),
              content: SizedBox(width: 360, child: SingleChildScrollView(child: list(c, set))),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(c, picked.toList()), child: const Text('Done')),
              ],
            ),
    ),
  );
}

/// Adds [gs] to the library, asking for categories when the user has some and wants to be asked.
Future<void> addToLibrary(BuildContext context, List<Gallery> gs) async {
  List<String>? cats;
  if (app.shelf.categories.isNotEmpty && app.settings.b('lib.askCategory')) {
    cats = await pickCategories(context);
    if (cats == null) return;
  }
  app.shelf.addAll(gs, categories: cats);
  if (context.mounted) toast(context, gs.length == 1 ? 'Added to library' : 'Added ${gs.length} to library');
}

Future<void> changeCategories(BuildContext context, List<Gallery> gs) async {
  final keys = [for (final g in gs) g.seriesKey];
  final shared = [
    for (final c in app.shelf.categories)
      if (keys.every((k) => app.shelf[k]?.categories.contains(c.id) ?? false)) c.id,
  ];
  final cats = await pickCategories(context, initial: shared, title: 'Categories');
  if (cats == null) return;
  app.shelf.addAll(gs);
  app.shelf.setCategories(keys, cats);
}

/// What is saved on disk for [g]'s series (or [g] itself).
LibraryItem? savedFor(Gallery g) => app.library.byKey[g.seriesKey] ?? savedSeries(g.key) ?? app.library.byKey[g.key];

/// Takes [gs] out of the library. Downloaded ones ask whether their files go too; kept files
/// leave them in All as downloads. [context] is the tapped control's, for the menu.
Future<void> removeFromLibrary(BuildContext context, List<Gallery> gs) async {
  final saved = [for (final g in gs) ?savedFor(g)];
  var delete = false;
  if (saved.isNotEmpty) {
    bool? choice;
    await showActions(context, [
      const MenuAct.header('Also delete the files?'),
      MenuAct('Remove, keep the files', () => choice = false, icon: Icons.bookmark_remove_outlined),
      MenuAct('Remove and delete the files', () => choice = true, icon: Icons.delete_outline, danger: true),
    ]);
    if (choice == null) return;
    delete = choice!;
  }
  final removed = [for (final g in gs) ?app.shelf.remove(g.seriesKey)];
  if (delete) {
    for (final it in saved) {
      try {
        await app.library.delete(it);
      } catch (err) {
        if (context.mounted) toast(context, 'Could not delete ${it.gallery.title}: $err');
        return;
      }
    }
  }
  if (!context.mounted) return;
  if (delete) {
    toast(context, 'Removed and deleted');
  } else if (removed.isNotEmpty) {
    toast(context, removed.length == 1 ? 'Removed from library' : 'Removed ${removed.length} from library', undo: () {
      for (final e in removed) {
        app.shelf.restore(e);
      }
    });
  }
}

Future<void> newCategory(BuildContext context) async {
  final name = await promptText(context, 'New category');
  if (name != null && name.trim().isNotEmpty) app.shelf.addCategory(name);
}

Future<void> renameCategory(BuildContext context, ShelfCategory c) async {
  final name = await promptText(context, 'Rename category', initial: c.name);
  if (name != null && name.trim().isNotEmpty) app.shelf.renameCategory(c.id, name);
}

Future<void> deleteCategory(BuildContext context, ShelfCategory c) async {
  if (await confirm(context, 'Delete "${c.name}"?', 'Its titles stay in the library.', ok: 'Delete', danger: true)) {
    app.shelf.deleteCategory(c.id);
  }
}

/// Library actions for a cover's menu.
List<MenuAct> libraryActions(BuildContext context, Gallery g) => app.shelf.contains(g)
    ? [
        if (app.shelf.categories.isNotEmpty) MenuAct('Categories…', () => changeCategories(context, [g]), icon: Icons.label_outline),
        MenuAct('Remove from library', () => removeFromLibrary(context, [g]), icon: Icons.bookmark),
      ]
    : [MenuAct('Add to library', () => addToLibrary(context, [g]), icon: Icons.bookmark_add_outlined)];
