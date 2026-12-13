import 'package:flutter/foundation.dart';

import 'downloads.dart';
import 'l10n.dart';
import 'settings.dart';

/// What else should go on with the screen off, as its notice says it: a checkup of extensions.
final otherWork = ValueNotifier<String?>(null);

/// Asks the system to keep Hon running while downloads are left or [otherWork] runs: [show] gets
/// the text for its notice, or null once nothing is left (paused, done, or `dl.background` off).
/// On Android this is a foreground service, without which Android stops Hon soon after the screen
/// goes off.
class KeepRunning {
  final Downloads downloads;
  final Settings settings;
  final void Function(String? text) show;
  String? _shown;

  KeepRunning(this.downloads, this.settings, this.show) {
    downloads.addListener(_update);
    settings.addListener(_update);
    otherWork.addListener(_update);
    _update();
  }

  void _update() {
    final left = !settings.b('dl.background') || downloads.paused
        ? 0
        : downloads.tasks.where((t) => t.status == DlStatus.queued || t.status == DlStatus.running).length;
    final text = [if (left > 0) plural(left, '{n} download left', '{n} downloads left'), ?otherWork.value].join(' · ');
    final shown = text.isEmpty ? null : text;
    if (shown == _shown) return;
    _shown = shown;
    show(shown);
  }

  void dispose() {
    downloads.removeListener(_update);
    settings.removeListener(_update);
    otherWork.removeListener(_update);
  }
}
