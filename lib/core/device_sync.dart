import 'dart:async';
import 'dart:io';

import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;
import 'package:flutter/foundation.dart';

import 'backup.dart';
import 'history.dart';
import 'l10n.dart';
import 'linking.dart';
import 'nearby.dart';
import 'net.dart';
import 'relays.dart';
import 'secrets.dart';
import 'settings.dart';
import 'shelf.dart';
import 'store.dart';
import 'sync.dart';
import 'sync_extensions.dart';
import 'sync_keys.dart';
import 'sync_link.dart';
import 'synced_settings.dart';
import 'work.dart';

/// This device and the ones the user linked to it: linking, what each is up to, and stopping.
class DeviceSync extends ChangeNotifier {
  DeviceSync({required Shelf shelf, required History history, required this.settings, required this.secrets, required this.net, required this.backups, required this.file, required SyncedExtensions extensions})
      : _sync = Sync(shelf, history, [SyncedSettings(settings), extensions]) {
    this.extensions = ExtensionSync(_sync, extensions)..addListener(notifyListeners);
    _sync.onWaiting = () => unawaited(this.extensions.run());
  }

  final Settings settings;
  final Secrets secrets;
  final Net net;
  final Backups backups;
  final JsonFile file;
  final Sync _sync;

  /// Following what was installed and uninstalled on the other devices.
  late final ExtensionSync extensions;

  /// What the system calls this device, for one the user gave no name.
  String systemName = switch (Platform.operatingSystem) {
    'android' => 'Android',
    'ios' => 'iOS',
    _ => Platform.localHostname,
  };

  /// How a relay is reached.
  @visibleForTesting
  late Future<WebSocket> Function(Uri) connect = net.socket;

  @visibleForTesting
  late Nearby nearby = Nearby();

  String get _through => settings.s('sync.through');
  Nearby? get _nearby => _through == 'relays' ? null : nearby;

  SyncLink? _link;
  var _paused = DateTime(0);
  var _said = ('', '', '');

  String get _name => switch (settings.s('sync.name').trim()) { '' => systemName, final n => n };
  String get name => deviceName(_name);

  bool get linked => _shown != null || _link != null;
  List<LinkedDevice> get devices => _shown?.devices ?? _link?.devices ?? const [];
  DateTime? get leftAt => _shown?.leftAt ?? _link?.leftAt;

  /// Why the keys can't be kept: the link goes when Hon closes. Null when they are.
  String? get unkept => linked ? secrets.problem : null;

  /// Why nothing goes through, in words for the user; null when it does.
  String? get problem {
    return switch (_shown != null ? _shown!.failure : _link?.failure) {
      null => null,
      LinkLost() => tr('Stop syncing here and link this device again'),
      final RelaysFailed e => tr('No relay could be used: {why}', {'why': e.why}),
      final e => '$e',
    };
  }

  /// The addresses in the user's list; a bare name is a secure one.
  static List<String> relaysIn(String text) => [
        for (final r in text.split(RegExp(r'[\s,]+')))
          if (Uri.tryParse(r.contains('://') ? r : 'wss://$r') case final u? when r.isNotEmpty && (u.isScheme('wss') || u.isScheme('ws')) && u.host.isNotEmpty) '$u',
      ];

  Room _rooms(SyncKey key, void Function(Left) onNotice, {void Function()? onReady}) =>
      Room(key, relays: _through == 'wifi' ? const [] : relaysIn(settings.s('sync.relays')), connect: (u) => connect(u), onNotice: onNotice, onReady: onReady);

  /// Goes on with the devices linked before, if there are any.
  Future<void> start() async {
    _said = (_name, settings.s('sync.relays'), _through);
    settings
      ..part('sync.').addListener(_settings)
      ..addListener(_mine);
    extensions.store.addListener(_mine);
    _retries = Awake.periodic(const Duration(hours: 1), () => unawaited(extensions.run(retry: true)));
    if (SyncKeys.of(secrets) case final keys?) await _begin(keys);
  }

  AwakeTimer? _due, _retries;

  /// Notes what the user changed here, once they pause.
  void _mine() {
    if (!_sync.unnoted) return;
    _due?.cancel();
    _due = Awake.timer(const Duration(seconds: 1), () => unawaited(_sync.follow().then((_) {}, onError: (Object _) {})));
  }

  void _settings() {
    final now = (_name, settings.s('sync.relays'), _through);
    if (now == _said) return;
    if (now.$2 != _said.$2 || now.$3 != _said.$3) _link?.enter();
    if (now.$1 != _said.$1) _link?.rename(name);
    _said = now;
    notifyListeners();
  }

  Future<void> _begin(SyncKeys keys, {OtherDevice? other, bool joining = false}) async {
    final l = SyncLink(
      sync: _sync, file: file, keys: keys, name: name, rooms: _rooms, nearby: () => _nearby, beforeJoin: backups.keepNow,
      onKeys: (k) async => k == null ? await stop() : await k.save(secrets),
    )..addListener(notifyListeners);
    _link = l;
    notifyListeners();
    try {
      await l.open(joining: joining, host: other);
    } on Stopped {
      // Unlinked meanwhile.
    } on Object catch (e) {
      l.failure = e;
      notifyListeners();
    }
  }

  /// Shows a code for another device. Once its [LinkOffer.guest] came, [accept] or
  /// [LinkOffer.refuse]; close it when it's not wanted any more.
  LinkOffer offer() => LinkOffer(_rooms, name: name, keys: _link?.keys ?? SyncKeys(SyncKey.random(), DeviceKey.random()), nearby: _nearby);

  Future<void> accept(LinkOffer o) async {
    // Kept first: once the other has the key, this one must too.
    final first = _link == null;
    if (first) await o.keys.save(secrets);
    final OtherDevice other;
    try {
      other = await o.accept();
    } on Object {
      if (first) await SyncKeys.forget(secrets);
      rethrow;
    }
    if (_link case final l?) {
      l.meet(other);
    } else {
      await _begin(o.keys, other: other);
    }
    notifyListeners();
  }

  /// Links this device to the one that shows [code], and gives that one's name. [at] and [onReach]
  /// as [joinWith] has them. Throws [LinkFailed], [RelaysFailed] or [Stopped].
  Future<String> join(LinkCode code, Stop stop, {List<String> at = const [], void Function(Future<bool> Function(Address))? onReach}) async {
    if (linked) throw StateError(tr('This device is already linked'));
    final (:keys, :host) = await joinWith(code, _rooms, name: name, stop: stop, nearby: _nearby, at: [for (final a in at) ?addressIn(a)], onReach: onReach);
    await keys.save(secrets);
    await _begin(keys, other: host, joining: true);
    return host.name;
  }

  /// The user's answer to changes of a device that take titles away here ([LinkedDevice.removes]).
  void answer(String public, {required bool remove}) => _link?.answer(public, remove: remove);

  /// Whether devices on this network are talked to directly.
  bool get direct => _nearby != null;

  /// Looks for the linked devices on this network now.
  Future<void> look() async => _link?.look();

  /// Whether a linked device answers at [a].
  Future<bool> reach(Address a) async => await _link?.reach(a) ?? false;

  /// Where the others can reach this device.
  Future<List<String>> addresses() async => _shown != null ? const ['192.168.1.20'] : [for (final a in await _nearby?.addresses() ?? const <Address>[]) addressText(a)];

  Future<void> remove(String public) async => _link?.remove(public);

  /// This device goes on by itself, with everything it has.
  Future<void> stop() async {
    extensions.stop();
    _link?.dispose();
    _link = null;
    await SyncKeys.forget(secrets);
    file.schedule(() => const <String, Object>{});
    notifyListeners();
    await _sync.stop();
  }

  /// Takes and leaves what there is now.
  Future<void> now() async => _link?.now();

  void away() {
    _paused = DateTime.now();
    unawaited(now());
  }

  /// Connections don't outlive a while in the background, and say so only when used.
  void back() {
    if (DateTime.now().difference(_paused) > const Duration(seconds: 20)) {
      _link?.enter();
      if (linked) unawaited(extensions.run(retry: true));
    }
  }

  @override
  void dispose() {
    settings
      ..part('sync.').removeListener(_settings)
      ..removeListener(_mine);
    extensions.store.removeListener(_mine);
    _due?.cancel();
    _retries?.cancel();
    extensions.dispose();
    _link?.dispose();
    super.dispose();
  }

  ({List<LinkedDevice> devices, DateTime? leftAt, Object? failure})? _shown;

  /// For screenshots of what the user sees.
  @visibleForTesting
  void show(({List<LinkedDevice> devices, DateTime? leftAt, Object? failure})? state) {
    _shown = state;
    notifyListeners();
  }
}
