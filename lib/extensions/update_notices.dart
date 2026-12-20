import '../core/l10n.dart';
import '../core/notices.dart';
import 'extensions.dart';

/// Once for each set of updates: what was installed automatically, or what's waiting.
class ExtensionUpdateNotices {
  final Extensions extensions;

  /// Asks about updates that would reach further, for the notice's "Update all".
  final AskReach? ask;
  ExtensionUpdateNotices(this.extensions, {this.ask});
  final _told = <String>{};

  Notice? next() {
    final ext = extensions;
    final held = ext.held.values.toList();
    final heldKey = [for (final w in held) w.id].join(',');
    if (ext.justUpdated.isNotEmpty) {
      final names = ext.justUpdated;
      ext.justUpdated = [];
      return Notice(names.length <= 3 ? tr('Updated {names}', {'names': listed(names)}) : plural(names.length, 'Updated 1 extension', 'Updated {n} extensions'), tr('See'));
    }
    if (held.isNotEmpty && !ext.checking && _told.add('held:$heldKey')) {
      return Notice(held.length == 1 ? tr('{name} needs your OK to update', {'name': held.single.name}) : plural(held.length, '1 update needs your OK', '{n} updates need your OK'), tr('See'));
    }
    if (ext.updateMode == 'notify' && !ext.checking) {
      final p = ext.pending;
      final key = [for (final u in p) '${u.installed.id}@${u.entry.version}'].join(',');
      if (p.isEmpty || !_told.add(key)) return null;
      return Notice(
        p.length == 1 ? tr('{name} {version} is out', {'name': p.single.entry.name, 'version': p.single.entry.version}) : plural(p.length, '1 extension update', '{n} extension updates'),
        p.length == 1 ? tr('Update') : tr('Update all'),
        run: () => ext.updateAll(ask: ask),
      );
    }
    return null;
  }
}
