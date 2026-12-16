import 'l10n.dart';
import 'updates.dart';

/// A message with one action. Without [run], the action opens the place the message is about.
class Notice {
  final String message, label;
  final void Function()? run;
  final Duration shown;
  const Notice(this.message, this.label, {this.run, this.shown = const Duration(seconds: 6)});
}

/// Once per version, when an update needs the user.
class UpdateNotices {
  final Updater updates;
  UpdateNotices(this.updates);
  final _told = <String>{};

  Notice? next() {
    final u = updates, m = u.offer;
    if (m == null) return null;
    String? message;
    String label = tr('See');
    void Function()? run;
    if (u.wantsAttention) {
      if (u.phase == UpdatePhase.available) {
        message = tr('Hon {version} is out', {'version': m.version});
      } else if (u.target?.onClose ?? false) {
        message = tr('Hon {version} is ready', {'version': m.version});
        label = tr('Restart now');
        run = () => u.install(restart: true);
      } else if (!u.needsPermission) {
        message = tr('Hon {version} is ready to install', {'version': m.version});
        label = tr('Install');
        run = u.install;
      } else {
        message = tr('Hon {version} is ready. Allow it to install updates', {'version': m.version});
      }
    } else if (u.scheduled && u.mode == 'auto') {
      message = tr('Hon {version} will be installed when you close it', {'version': m.version});
      label = tr('Restart now');
      run = () => u.install(restart: true);
    }
    if (message == null || !_told.add('${m.version}/$message')) return null;
    return Notice(message, label, run: run, shown: const Duration(seconds: 8));
  }
}
