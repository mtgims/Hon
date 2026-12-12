import 'downloads.dart';
import 'l10n.dart';
import 'settings.dart';

/// Asks the system to keep Hon running while downloads are left: [show] gets the text for its
/// notice, or null once nothing is left (paused, done, or `dl.background` off). On Android this
/// is a foreground service, without which downloads stop when the screen goes off.
class KeepRunning {
  final Downloads downloads;
  final Settings settings;
  final void Function(String? text) show;
  String? _shown;

  KeepRunning(this.downloads, this.settings, this.show) {
    downloads.addListener(_update);
    settings.addListener(_update);
    _update();
  }

  void _update() {
    final left = !settings.b('dl.background') || downloads.paused
        ? 0
        : downloads.tasks.where((t) => t.status == DlStatus.queued || t.status == DlStatus.running).length;
    final text = left == 0 ? null : plural(left, '{n} download left', '{n} downloads left');
    if (text == _shown) return;
    _shown = text;
    show(text);
  }

  void dispose() {
    downloads.removeListener(_update);
    settings.removeListener(_update);
  }
}
