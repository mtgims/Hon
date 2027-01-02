import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/doubt.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import 'kit/kit.dart';

/// On a title's page, when its source's answer looked wrong and the library's was kept.
class DoubtNotice extends StatelessWidget {
  const DoubtNotice(this.g, this.doubt, {super.key, required this.onRetry, required this.onBelieved, this.padding = EdgeInsets.zero});
  final Gallery g;
  final Doubt doubt;
  final VoidCallback onRetry;
  final void Function(Gallery now) onBelieved;
  final EdgeInsets padding;

  Future<void> _believe() async {
    if (await app.series.believe(g.seriesKey) case final now?) onBelieved(now);
  }

  @override
  Widget build(BuildContext context) {
    final color = Palette(context).muted;
    return Padding(
      padding: padding,
      child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
        Row(children: [
          Icon(Icons.help_outline, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(doubt.says(app.sources[g.source]?.name ?? g.source), style: TextStyle(color: color))),
        ]),
        TextButton(onPressed: () => unawaited(_believe()), child: Text(tr('Use it anyway'))),
        TextButton(onPressed: onRetry, child: Text(tr('Retry'))),
      ]),
    );
  }
}
