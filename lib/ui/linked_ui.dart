import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/linked_folders.dart' show Missing;
import '../core/models.dart';
import 'kit/kit.dart';

IconData missingIcon(Missing m) => m == Missing.folder ? Icons.link_off : Icons.error_outline;

/// Says so when [g]'s files, read where they are, can't be reached now.
class MissingNotice extends StatelessWidget {
  const MissingNotice(this.g, {super.key, this.padding = EdgeInsets.zero});
  final Gallery g;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.linked,
        builder: (context, _) {
          final gone = app.linked.missing(g.seriesKey), color = Palette(context).muted;
          if (gone == null) return const SizedBox.shrink();
          return Padding(
            padding: padding,
            child: Row(children: [
              Icon(missingIcon(gone), color: color, size: 20),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(gone == Missing.files ? tr('Files not found') : '${app.linked.whyAway(app.linked.folderOf(g.seriesKey)!)}',
                      style: TextStyle(color: color))),
            ]),
          );
        },
      );
}
