import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../core/app.dart';
import '../core/device_sync.dart';
import '../core/l10n.dart';
import '../core/linking.dart';
import '../core/nearby.dart';
import '../core/relays.dart';
import '../core/sync.dart' show Removes;
import '../core/sync_keys.dart';
import '../core/sync_link.dart';
import '../core/work.dart';
import '../platform/code_camera.dart';
import 'kit/kit.dart';
import 'settings_screen.dart' show OptList;
import 'tokens.dart';
import 'widgets.dart';

/// Settings › Sync: linking devices, and those that are.
class SyncPage extends StatefulWidget {
  const SyncPage({super.key});
  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  var _here = const <String>[];

  @override
  void initState() {
    super.initState();
    unawaited(app.sync.look());
    app.sync.addListener(_find);
    _find();
  }

  /// This device listens only once it's linked, and moves from one network to another.
  void _find() => unawaited(app.sync.addresses().then((a) {
        if (mounted && !listEquals(a, _here)) setState(() => _here = a);
      }));

  @override
  void dispose() {
    app.sync.removeListener(_find);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.sync, app.secrets]),
        builder: (context, _) {
          final s = app.sync;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (s.linked) ..._linked(context, s) else ..._apart(context),
            OptList('What to sync', title: tr('What to sync')),
            const OptList('Sync', except: {'sync.name'}),
            if (s.linked)
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.link_off, size: 18),
                  label: Text(tr('Stop syncing…')),
                  onPressed: () async {
                    if (await confirm(context, tr('Stop syncing?'), tr('This device keeps everything it has.'), ok: tr('Stop syncing'))) await app.sync.stop();
                  },
                ),
              ),
          ]);
        },
      );

  List<Widget> _apart(BuildContext context) => [
        Section(title: tr('Link your devices'), help: tr('Your library, what you read, filters, searches and extensions, encrypted, over your Wi-Fi and public relays.'), children: [
          _row(context, Icons.qr_code_2, tr('Show a code'), () => showCode(context), help: tr('Then scan it or type it on the other device')),
          if (CodeCamera.supported) _row(context, Icons.qr_code_scanner, tr('Scan a code'), () => scanCode(context), help: tr("From the device that's showing it")),
          _row(context, Icons.keyboard_alt_outlined, tr('Enter a code…'), () => enterCode(context), help: CodeCamera.supported ? '' : tr("From the device that's showing it")),
        ]),
        Section(children: [_name(context, null, tr("This device's name"), app.sync.name)]),
      ];

  static Widget _name(BuildContext context, IconData? icon, String title, String help) => FieldRow(
        leading: icon == null ? null : Icon(icon),
        title: title,
        help: help,
        small: true,
        control: RowIconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: tr('Rename'),
            onPressed: () async {
              final n = await promptText(context, tr("This device's name"), initial: app.sync.name);
              if (n != null) app.settings.set('sync.name', n.trim().isEmpty ? null : n.trim());
            }),
      );

  static Widget _row(BuildContext context, IconData icon, String title, VoidCallback onTap, {String help = ''}) => FieldRow(
      leading: Icon(icon), title: title, help: help, small: true, control: Icon(Icons.chevron_right, color: Palette(context).muted), onTap: onTap);

  List<Widget> _linked(BuildContext context, DeviceSync s) {
    final left = s.leftAt;
    return [
      if (s.problem case final p?) _notice(Icon(Icons.error_outline, color: StatusColors.bad(context)), tr('Not syncing'), p),
      if (s.unkept case final p?) _notice(Icon(Icons.warning_amber, color: StatusColors.warn(context)), tr('Linked only until Hon closes'), p[0].toUpperCase() + p.substring(1)),
      for (final d in s.devices)
        if (d.removes case final r?) _asks(context, d, r),
      for (final x in s.extensions.asks) _uninstalled(x),
      if (s.extensions.installing case (final done, final all))
        Section(children: [
          FieldRow(leading: const SizedBox.square(dimension: 24, child: Spinner()), title: plural(all, 'Installing 1 extension', 'Installing extensions: {done} of {n}', {'done': done}), small: true, control: const SizedBox.shrink()),
        ])
      else if (s.extensions.notHere case final l when l.isNotEmpty)
        Section(children: [
          _row(context, Icons.extension_off_outlined, plural(l.length, '1 extension isn’t on this device', '{n} extensions aren’t on this device'), () => _showNotHere(context), help: listed([for (final x in l) x.name])),
        ]),
      Section(title: tr('Devices'), children: [
        _name(context, Icons.check_circle_outline, s.name, [tr('This device'), ..._here.take(1), if (left != null) tr('sent {when}', {'when': timeAgo(left)})].join(' · ')),
        for (final d in s.devices)
          FieldRow(
            key: ValueKey(d.public),
            leading: const Icon(Icons.devices_other),
            title: d.name,
            help: [if (d.near) tr('On this network'), d.getting ? tr('Getting its library…') : d.at == null ? tr('Nothing from it yet') : tr('Last changes {when}', {'when': timeAgo(d.at!)})].join(' · '),
            small: true,
            control: MenuButton(Icons.more_vert, tr('More'), () => [
              if (!d.near && s.direct) MenuAct(tr('Enter an address…'), () => enterAddress(context, app.sync.reach), icon: Icons.lan_outlined),
              MenuAct(tr('Remove…'), () => _remove(context, d), icon: Icons.link_off, danger: true),
            ]),
          ),
        _row(context, Icons.add, tr('Link another device'), () => showCode(context)),
      ]),
    ];
  }

  static Widget _notice(Icon icon, String title, String help) =>
      Section(children: [FieldRow(leading: icon, title: title, help: help, helpLines: 4, small: true, control: const SizedBox.shrink())]);

  static Future<void> _showNotHere(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const NotHereScreen()));

  Widget _uninstalled(({String id, String name}) x) => Section(children: [
        FieldRow(
          key: ValueKey(x.id),
          leading: const Icon(Icons.extension_off_outlined),
          title: tr('{name} was uninstalled on another device', {'name': x.name}),
          help: tr('You’re signed in to it here.'),
          control: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, alignment: WrapAlignment.end, children: [
            OutlinedButton(onPressed: () => app.sync.extensions.answer(x.id, uninstall: true), child: Text(tr('Uninstall here too'))),
            FilledButton(onPressed: () => app.sync.extensions.answer(x.id, uninstall: false), child: Text(tr('Keep it'))),
          ]),
        ),
      ]);

  static String _removed(Removes r) => listed([
        if (r.titles > 0) plural(r.titles, '1 title', '{n} titles'),
        if (r.rules > 0) plural(r.rules, '1 filter rule', '{n} filter rules'),
        if (r.extensions > 0) plural(r.extensions, '1 extension', '{n} extensions'),
      ]);

  Widget _asks(BuildContext context, LinkedDevice d, Removes r) => Section(children: [
        FieldRow(
          leading: Icon(Icons.warning_amber, color: StatusColors.warn(context)),
          title: tr('{name} removed {what}', {'name': d.name, 'what': _removed(r)}),
          help: tr('Remove them here too, or keep them on every device?'),
          control: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, alignment: WrapAlignment.end, children: [
            OutlinedButton(onPressed: () => app.sync.answer(d.public, remove: true), child: Text(tr('Remove here too'))),
            FilledButton(onPressed: () => app.sync.answer(d.public, remove: false), child: Text(tr('Keep everything'))),
          ]),
        ),
      ]);

  Future<void> _remove(BuildContext context, LinkedDevice d) async {
    if (!await confirm(context, tr('Remove {name}?', {'name': d.name}), tr('It keeps what it has and gets nothing new.'), ok: tr('Remove'), danger: true)) return;
    try {
      await app.sync.remove(d.public);
    } on Stopped {
      // Unlinked meanwhile.
    } on Exception catch (e) {
      if (context.mounted) toast(context, linkProblem(e));
    }
  }
}

/// Extensions of the other devices that couldn't be installed here, and why.
class NotHereScreen extends StatelessWidget {
  const NotHereScreen({super.key});

  @override
  Widget build(BuildContext context) => SettingsLook(
        child: ListenableBuilder(
          listenable: app.sync.extensions,
          builder: (context, _) {
            final x = app.sync.extensions, side = isDesktop(context) ? 28.0 : 16.0;
            return Pane(
              title: tr('Not on this device'),
              onBack: () => Navigator.of(context).maybePop(),
              body: x.installing != null
                  ? const Center(child: Spinner())
                  : x.notHere.isEmpty
                      ? EmptyState(Icons.extension_outlined, tr('All your extensions are here'))
                      : SectionList(padding: withBarRoom(context, EdgeInsets.all(side)), maxWidth: 820, parts: [
                          LazySection(
                            title: tr('Not installed'),
                            trailing: TextButton(onPressed: () => x.run(retry: true), child: Text(tr('Try again'))),
                            rows: x.notHere.length,
                            row: (context, i) => FieldRow(
                                key: ValueKey(x.notHere[i].id), leading: const Icon(Icons.extension_off_outlined), title: x.notHere[i].name, help: x.notHere[i].why, helpLines: 3, control: const SizedBox.shrink(), small: true),
                          ),
                        ]),
            );
          },
        ),
      );
}

String linkProblem(Object e) => switch (e) {
      LinkFailed(problem: LinkProblem.refused) => tr('The other device said no'),
      LinkFailed(problem: LinkProblem.used) => tr('Another device already used this code'),
      LinkFailed(problem: LinkProblem.expired) => tr('The other device didn’t answer. Get a new code there.'),
      LinkFailed(problem: LinkProblem.notFound) => tr('Not found. Both devices need to be on the same Wi-Fi, and a VPN can keep them apart.'),
      RelaysFailed(:final why) => tr('No relay could be used: {why}', {'why': why}),
      FormatException() => tr('The other device sent something Hon can’t read'),
      _ => '$e',
    };

Future<void> showCode(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ShowCodeScreen()));

/// Calls a device where the user says it is, for one this network doesn't show.
Future<void> enterAddress(BuildContext context, Future<bool> Function(Address) reach) async {
  final text = await promptText(context, tr('Enter an address'), help: tr('As the other device shows it, like 192.168.1.5'), ok: tr('Connect'));
  if (text == null || !context.mounted) return;
  final a = addressIn(text);
  if (a == null) return toast(context, tr('That isn’t an address on a home network'));
  if (!await reach(a) && context.mounted) toast(context, tr('No answer from {address}', {'address': addressText(a)}));
}

Future<void> enterCode(BuildContext context) async {
  final text = await promptText(context, tr('Enter a code'), help: tr('12 letters and numbers, from Settings › Sync on the other device'), ok: tr('Link'));
  if (text == null || !context.mounted) return;
  final code = LinkCode.fromLink(text) ?? LinkCode.parse(text);
  if (code == null) return toast(context, tr('That code has a mistake in it'));
  await _join(context, code, LinkCode.addressesOf(text));
}

/// A code opened as a link. A web page can hold one too, so the user is asked first.
Future<void> linkFrom(BuildContext context, LinkCode code, [List<String> at = const []]) async {
  if (app.sync.linked) return toast(context, tr('This device is already linked'));
  if (!await confirm(context, tr('Link this device?'), tr('Only if you’re looking at this code on another device of yours: it gets your library, what you read, filters, searches and extensions.'), ok: tr('Link'))) return;
  if (context.mounted) await _join(context, code, at);
}

Future<void> _join(BuildContext context, LinkCode code, List<String> at) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => EnterCodeScreen(code, at: at)));

Future<void> scanCode(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ScanCodeScreen()));

/// The camera inside Hon: not every phone's own opens the link in a code.
class ScanCodeScreen extends StatefulWidget {
  const ScanCodeScreen({super.key});
  @override
  State<ScanCodeScreen> createState() => _ScanCodeScreenState();
}

class _ScanCodeScreenState extends State<ScanCodeScreen> {
  late final _camera = CodeCamera(_seen);
  late final AppLifecycleListener _life;
  var _other = false;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onHide: _camera.close, onShow: _camera.open);
    unawaited(_camera.open());
  }

  void _seen(String text) {
    if (!mounted) return;
    final code = LinkCode.fromLink(text);
    if (code == null) return setState(() => _other = true);
    unawaited(_camera.close());
    unawaited(Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => EnterCodeScreen(code, at: LinkCode.addressesOf(text)))));
  }

  Future<void> _type() async {
    final nav = Navigator.of(context);
    nav.pop();
    await enterCode(nav.context);
  }

  @override
  void dispose() {
    _life.dispose();
    _camera.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SettingsLook(
        child: ListenableBuilder(
          listenable: _camera,
          builder: (context, _) => Pane(
            title: tr('Scan a code'),
            onBack: () => Navigator.of(context).maybePop(),
            body: switch (_camera.problem) {
              null => _scanning(context),
              final p => EmptyState(
                  Icons.no_photography_outlined,
                  switch (p) {
                    CameraProblem.denied => tr('Hon isn’t allowed to use the camera. The system’s settings can allow it.'),
                    CameraProblem.missing => tr('This device has no camera'),
                    CameraProblem.failed => tr('The camera didn’t open'),
                  },
                  action: FilledButton(onPressed: _type, child: Text(tr('Enter a code…')))),
            },
          ),
        ),
      );

  Widget _scanning(BuildContext context) => SingleChildScrollView(
        padding: withBarRoom(context, const EdgeInsets.all(24)),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(children: [
              Text(tr('On the other device, open Settings › Sync › Show a code'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 20),
              ClipRRect(
                borderRadius: BorderRadius.circular(Radii.md),
                child: AspectRatio(aspectRatio: 1, child: ColoredBox(color: Colors.black, child: _picture())),
              ),
              const SizedBox(height: 24),
              _other ? Text(tr('That isn’t a code from Hon'), textAlign: TextAlign.center) : _Waiting(tr('Looking for a code…')),
            ]),
          ),
        ),
      );

  Widget _picture() {
    final c = _camera.controller, size = c?.value.previewSize;
    if (c == null || size == null) return const SizedBox.expand();
    final wide = const {DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight}.contains(c.value.deviceOrientation);
    return Semantics(
      label: tr('Camera'),
      image: true,
      child: FittedBox(
        fit: BoxFit.cover,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(width: wide ? size.longestSide : size.shortestSide, height: wide ? size.shortestSide : size.longestSide, child: CameraPreview(c)),
      ),
    );
  }
}

/// The code another device needs, then the question whether to let it in.
class ShowCodeScreen extends StatefulWidget {
  const ShowCodeScreen({super.key});
  @override
  State<ShowCodeScreen> createState() => _ShowCodeScreenState();
}

class _ShowCodeScreenState extends State<ShowCodeScreen> {
  late LinkOffer _offer;
  final _direct = app.sync.direct;
  var _here = const <String>[];
  var _linking = false;
  String? _failed;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _failed = null;
    final o = _offer = app.sync.offer();
    unawaited(_wait(o));
    unawaited(o.addresses.then((a) {
      if (mounted && identical(o, _offer)) setState(() => _here = a);
    }));
  }

  Future<void> _wait(LinkOffer o) async {
    try {
      final guest = await o.guest;
      if (!mounted) return;
      final yes = await confirm(context, tr('Link “{name}”?', {'name': guest.name}), tr('Only if you just scanned or entered the code on it: it gets your library, what you read, filters, searches and extensions.'), ok: tr('Link'));
      if (!mounted) return;
      setState(() => _linking = true);
      if (!yes) {
        await o.refuse();
        if (mounted) Navigator.of(context).pop();
        return;
      }
      await app.sync.accept(o);
      if (!mounted) return;
      toast(context, tr('Linked with {name}', {'name': guest.name}));
      Navigator.of(context).pop();
    } on Stopped {
      // The page was left.
    } on Exception catch (e) {
      if (mounted) {
        setState(() {
          _linking = false;
          _failed = e is LinkFailed ? tr('This code is no longer good') : linkProblem(e);
        });
      }
    }
  }

  @override
  void dispose() {
    _offer.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SettingsLook(child: Builder(builder: _body));

  Widget _body(BuildContext context) {
    final text = Theme.of(context).textTheme, p = Palette(context), code = _offer.code;
    return Pane(
      title: tr('Link a device'),
      onBack: () => Navigator.of(context).maybePop(),
      body: _failed != null
          ? EmptyState(Icons.link_off, _failed!, action: FilledButton(onPressed: () => setState(_start), child: Text(tr('New code'))))
          : SingleChildScrollView(
              padding: withBarRoom(context, const EdgeInsets.all(24)),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(children: [
                    Text(tr('Scan this in Settings › Sync on the other device'), textAlign: TextAlign.center, style: text.titleMedium),
                    const SizedBox(height: 20),
                    Semantics(label: tr('QR code'), image: true, child: QrPicture('${code.linkAt(_here)}')),
                    const SizedBox(height: 24),
                    Text(tr('or type it there'), textAlign: TextAlign.center, style: text.bodyMedium?.copyWith(color: p.muted)),
                    const SizedBox(height: 8),
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      const SizedBox(width: 48),
                      Flexible(child: FittedBox(child: Text(code.shown, style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()], letterSpacing: 1.5)))),
                      RowIconButton(
                          icon: const Icon(Icons.copy),
                          tooltip: tr('Copy'),
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: code.shown));
                            toast(context, tr('Copied'));
                          }),
                    ]),
                    const SizedBox(height: 24),
                    _Waiting(_linking ? tr('Linking…') : tr('Waiting for the other device…')),
                    if (_direct && !_linking) ..._byAddress(context, _here, _offer.reach),
                  ]),
                ),
              ),
            ),
    );
  }
}

/// This device asking to be let in by the one that shows [code].
class EnterCodeScreen extends StatefulWidget {
  final LinkCode code;

  /// Where the other device says it is.
  final List<String> at;
  const EnterCodeScreen(this.code, {super.key, this.at = const []});
  @override
  State<EnterCodeScreen> createState() => _EnterCodeScreenState();
}

class _EnterCodeScreenState extends State<EnterCodeScreen> {
  final _stop = Stop();
  final _reach = Completer<Future<bool> Function(Address)>(), _direct = app.sync.direct;
  String? _failed;

  @override
  void initState() {
    super.initState();
    unawaited(_join());
  }

  Future<void> _join() async {
    try {
      final host = await app.sync.join(widget.code, _stop, at: widget.at, onReach: _reach.complete);
      if (!mounted) return;
      toast(context, tr('Linked with {name}', {'name': host}));
      Navigator.of(context).pop();
    } on Stopped {
      // The page was left.
    } on Object catch (e) {
      if (mounted) setState(() => _failed = e is StateError ? e.message : linkProblem(e));
    }
  }

  @override
  void dispose() {
    _stop.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SettingsLook(
        child: Builder(
          builder: (context) => Pane(
            title: tr('Link this device'),
            onBack: () => Navigator.of(context).maybePop(),
            body: _failed != null
                ? EmptyState(Icons.link_off, _failed!, action: FilledButton(onPressed: () => Navigator.of(context).pop(), child: Text(tr('Close'))))
                : Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        _Waiting(tr('Tap Link on the other device'), big: true),
                        if (_direct) ..._byAddress(context, const [], (a) async => (await _reach.future)(a)),
                      ]),
                    ),
                  ),
          ),
        ),
      );
}

/// For two devices that don't find each other: [here] is this one's address, to type on the other.
List<Widget> _byAddress(BuildContext context, List<String> here, Future<bool> Function(Address) reach) => [
      const SizedBox(height: 24),
      if (here.isNotEmpty) Text(tr('This device’s address: {address}', {'address': here.first}), textAlign: TextAlign.center, style: TextStyle(color: Palette(context).muted)),
      TextButton(onPressed: () => enterAddress(context, reach), child: Text(tr('Enter an address…'))),
    ];

class _Waiting extends StatelessWidget {
  final String text;
  final bool big;
  const _Waiting(this.text, {this.big = false});
  @override
  Widget build(BuildContext context) => big
      ? Column(mainAxisSize: MainAxisSize.min, children: [
          const Spinner(),
          const SizedBox(height: 20),
          Text(text, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
        ])
      : Row(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox.square(dimension: 18, child: Spinner()),
          const SizedBox(width: 12),
          Flexible(child: Text(text, style: TextStyle(color: Palette(context).muted))),
        ]);
}

/// [data] as a QR code: black on white in every theme, or many cameras don't see it.
class QrPicture extends StatelessWidget {
  final String data;
  const QrPicture(this.data, {super.key});

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(Radii.md),
        child: SizedBox.square(dimension: 248, child: CustomPaint(painter: _QrPainter(data))),
      );
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.data);
  final String data;
  late final _image = QrImage(QrCode(payload: QrPayload.fromString(data)));

  // The standard's quiet zone.
  static const _margin = 4;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final n = _image.moduleCount, cell = (size.shortestSide / (n + 2 * _margin)).floorToDouble(), from = (size.shortestSide - cell * n) / 2;
    final dark = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var row = 0; row < n; row++) {
      for (var col = 0; col < n;) {
        final start = col;
        while (col < n && _image.isDark(row, col)) {
          col++;
        }
        if (col > start) canvas.drawRect(Rect.fromLTWH(from + start * cell, from + row * cell, (col - start) * cell, cell), dark);
        col = math.max(col, start + 1);
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.data != data;
}
