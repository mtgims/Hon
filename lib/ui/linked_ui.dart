import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/library_item.dart';
import '../core/linked_folders.dart' show Missing;
import '../core/models.dart';
import 'kit/kit.dart';
import 'shelf_ui.dart' show savedFor;

IconData missingIcon(Missing m) => m == Missing.folder ? Icons.link_off : Icons.error_outline;

/// What's wrong with [g]'s files now, [item] when it's saved: read where they are, or in the library's folder.
Missing? missingNow(Gallery g, LibraryItem? item) =>
    app.linked.missing(g.seriesKey) ?? (item != null && app.library.isAway(item) ? Missing.folder : null);

/// Says so when [g]'s files can't be reached now.
class MissingNotice extends StatelessWidget {
  const MissingNotice(this.g, {super.key, this.padding = EdgeInsets.zero});
  final Gallery g;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.linked, app.library]),
        builder: (context, _) {
          final gone = missingNow(g, savedFor(g)), folder = app.linked.folderOf(g.seriesKey), color = Palette(context).muted;
          if (gone == null) return const SizedBox.shrink();
          return Padding(
            padding: padding,
            child: Row(children: [
              Icon(missingIcon(gone), color: color, size: 20),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(gone == Missing.files ? tr('Files not found') : '${folder == null ? app.library.whyAway() : app.linked.whyAway(folder)}',
                      style: TextStyle(color: color))),
            ]),
          );
        },
      );
}
