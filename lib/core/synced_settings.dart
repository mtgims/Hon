import 'settings.dart';
import 'sync.dart';

/// The user's filters, tabs and saved searches, as they are in the settings, for [Sync].
class SyncedSettings implements SyncedStore {
  SyncedSettings(this.settings);
  final Settings settings;

  static const _lists = {'rules': 'sync.filters', 'tabs': 'sync.searches', 'savedSearches': 'sync.searches', 'catalogue.tabs': 'sync.searches'};
  static const _names = 'disabledLists', _tags = 'bl.adultTags', _filters = 'sync.filters';
  static const _all = {..._lists, _names: _filters, _tags: _filters};

  /// The settings that say what stays on this device.
  static const switches = {'sync.filters', 'sync.searches', 'sync.extensions'};

  @override
  Set<String> get off => {for (final MapEntry(key: kind, value: by) in _all.entries) if (!settings.b(by)) kind};

  @override
  Object get stamp => Object.hashAll([for (final k in {..._all.keys, ..._all.values}) settings.versionOf(k)]);

  @override
  bool get whole => settings.store?.whole ?? true;

  @override
  bool get atOnce => true;

  @override
  Things get things => {
        for (final kind in _all.keys.toSet().difference(off))
          kind: switch ((kind, settings.raw(kind))) {
            (_names, final List l) => {for (final n in l) '$n': true},
            (_tags, final String text) => {'text': text},
            (_names || _tags, _) => const <String, Object?>{},
            (_, final List l) => l,
            _ => const [],
          },
      };

  @override
  Future<bool> save() async {
    try {
      await settings.save();
      return settings.store?.unreadable == null;
    } on Exception {
      // In the store's own error, which is shown and tried again.
      return false;
    }
  }

  @override
  void put(Things all) => settings.setAll({
        for (final MapEntry(key: kind, :value) in all.entries)
          kind: switch (value) {
            final Map m when kind == _tags => m['text'],
            final Map m => m.isEmpty ? null : [...m.keys],
            final List l => l.isEmpty ? null : l,
            _ => null,
          },
      });
}
