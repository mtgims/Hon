import '../core/l10n.dart';
import '../core/notices.dart';
import 'extensions.dart';

/// Once for each update: what was installed automatically, or what's waiting. While several
/// update, nothing until they're done.
class ExtensionUpdateNotices {
  final Extensions extensions;

  /// Asks about updates that would reach further, for the notice's "Update all".
  final AskReach? ask;
  ExtensionUpdateNotices(this.extensions, {this.ask});
  final _told = <String>{}, _toldHeld = <String>{};

  /// Whether any of [keys] is new to [told], which has them all from here on.
  static bool _news(Set<String> told, Iterable<String> keys) {
    final before = told.length;
    told.addAll(keys);
    return told.length > before;
  }

  Notice? next() {
    final ext = extensions;
    if (ext.checking || ext.updating) return null;
    final held = [for (final w in ext.held.values) if (!ext.refused(w)) w], ids = {for (final w in held) w.id};
    _toldHeld.retainAll(ids);
    if (ext.justUpdated.isNotEmpty) {
      final names = ext.justUpdated;
      ext.justUpdated = [];
      return Notice(names.length <= 3 ? tr('Updated {names}', {'names': listed(names)}) : plural(names.length, 'Updated 1 extension', 'Updated {n} extensions'), tr('See'));
    }
    if (_news(_toldHeld, ids)) {
      return Notice(held.length == 1 ? tr('{name} needs your OK to update', {'name': held.single.name}) : plural(held.length, '1 update needs your OK', '{n} updates need your OK'), tr('See'));
    }
    if (ext.updateMode == 'notify') {
      final p = ext.pending;
      if (!_news(_told, [for (final u in p) '${u.installed.id}@${u.entry.version}'])) return null;
      return Notice(
        p.length == 1 ? tr('{name} {version} is out', {'name': p.single.entry.name, 'version': p.single.entry.version}) : plural(p.length, '1 extension update', '{n} extension updates'),
        p.length == 1 ? tr('Update') : tr('Update all'),
        run: () => ext.updateAll(ask: ask),
      );
    }
    return null;
  }
}
