import 'dart:async';
import 'dart:io';

import 'package:extension_engine/extension_engine.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app.dart';
import '../core/query.dart';
import '../core/settings.dart';
import '../extensions/extension_source.dart';
import '../extensions/extensions.dart';
import '../extensions/protocol.dart';
import '../sources/source.dart';
import 'checkup_screen.dart';
import 'desktop.dart';
import 'extension_look.dart';
import 'settings_screen.dart';
import 'shell.dart';
import 'web_login.dart';
import 'widgets.dart';

/// The same page as Settings › Extensions, as its own section.
class ExtensionsScreen extends StatelessWidget {
  const ExtensionsScreen({super.key});
  @override
  Widget build(BuildContext context) => Pane(
        title: 'Extensions',
        body: SingleChildScrollView(
          padding: withBarRoom(context, EdgeInsets.all(isDesktop(context) ? 28 : 16)),
          child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 820), child: const ExtensionsPage())),
        ),
      );
}

class ExtensionsPage extends StatefulWidget {
  const ExtensionsPage({super.key});
  @override
  State<ExtensionsPage> createState() => _ExtensionsPageState();
}

class _ExtensionsPageState extends State<ExtensionsPage> {
  final updating = <String>{};

  Extensions get ext => app.extensions;

  @override
  void initState() {
    super.initState();
    unawaited(ext.checkIfDue(every: const Duration(minutes: 10)));
  }

  Future<void> _update(ExtensionUpdate u) => _guard(() async {
        setState(() => updating.add(u.installed.id));
        try {
          await ext.update(u);
        } finally {
          if (mounted) setState(() => updating.remove(u.installed.id));
        }
      });

  Future<void> _updateAll() async {
    setState(() => updating.addAll(ext.pending.map((u) => u.installed.id)));
    try {
      await ext.updateAll();
    } finally {
      if (mounted) setState(updating.clear);
    }
  }

  Future<void> _guard(Future<void> Function() f) async {
    try {
      await f();
    } on RepoException catch (e) {
      if (mounted) toast(context, e.message);
    } on ExtensionException catch (e) {
      if (mounted) toast(context, e.message);
    } on ArgumentError catch (e) {
      if (mounted) toast(context, '${e.message}');
    }
  }

  Future<void> _addRepo() => _guard(() async {
        final url = await promptText(context, 'Add a repo', ok: 'Continue',
            help: 'The link its author gives: the repo folder or its index.json');
        if (url == null || url.trim().isEmpty || !mounted) return;
        final repo = await ext.preview(url);
        if (!mounted) return;
        final n = repo.extensions.length;
        final ok = await confirm(
          context,
          'Add ${repo.name}?',
          '$n extension${n == 1 ? '' : 's'}.\n\n${repo.signed ? 'Signed. Key fingerprint:\n${repo.keys.map(keyFingerprint).join('\n')}\n\n'
              'If the author publishes a fingerprint, check that it matches. Hon will only accept this repo from that key from now on.' : 'Not signed: whoever controls the site that hosts it can change the code you run. Add it only if you trust that site.'}',
          ok: 'Add',
        );
        if (!ok || !mounted) return;
        ext.addRepo(repo);
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RepoPage(repo.url.toString())));
      });

  Future<void> _installFile() => _guard(() async {
        // Android has no type for .honx and would hide those files, so let anything through and
        // refuse what isn't an extension when reading it.
        final f = await openFile(acceptedTypeGroups: [
          Platform.isAndroid
              ? const XTypeGroup(label: 'Hon extensions')
              : const XTypeGroup(
                  label: 'Hon extensions',
                  extensions: ['js', 'honx'],
                  uniformTypeIdentifiers: ['com.netscape.javascript-source', 'public.zip-archive', 'public.data']),
        ]);
        if (f == null) return;
        final id = await ext.installFile(await f.readAsBytes());
        if (mounted) toast(context, 'Installed ${ext.installed[id]?.manifest['name'] ?? id}');
      });

  Future<void> _loadDev() => _guard(() async {
        final src = await promptText(context, 'Load for development', ok: 'Load',
            help: 'A file or a package\'s folder, or a link from this device or your local network (http://192.168.…:8000/main.js). '
                'Reloads whenever it changes');
        if (src == null || src.trim().isEmpty) return;
        final id = await ext.loadDev(src.trim());
        if (mounted) toast(context, 'Loaded ${ext.installed[id]?.manifest['name'] ?? id}');
      });

  List<MenuAct> _addMenu() => [
        MenuAct('Add a repo…', _addRepo, icon: Icons.add_link),
        MenuAct('Install from a file…', _installFile, icon: Icons.file_open_outlined),
        MenuAct('Load for development…', _loadDev, icon: Icons.code),
      ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: ext,
        builder: (context, _) {
          final pal = Palette(context), text = Theme.of(context).textTheme;
          final list = ext.installed.values.toList()..sort((a, b) => _name(a).toLowerCase().compareTo(_name(b).toLowerCase()));
          final pending = {for (final u in ext.pending) u.installed.id: u};
          final problems = [
            for (final e in ext.checkFailed.entries) '${e.key}: ${e.value}',
            for (final e in ext.updateFailed.entries) "Couldn't update ${e.key}: ${e.value}",
          ];
          final last = ext.lastChecked;
          final updatesSection = Section(
            title: 'Updates',
            children: [
              FieldRow(
                title: ext.checking
                    ? 'Checking the repos…'
                    : pending.isNotEmpty
                        ? '${pending.length} update${pending.length == 1 ? '' : 's'}'
                        : last == null
                            ? 'Not checked yet'
                            : 'Everything is up to date',
                help: ext.repos.isEmpty
                    ? 'Add a repo to get updates'
                    : last == null
                        ? 'Hon checks the repos you added'
                        : 'Checked ${timeAgo(last)}',
                // A big app size leaves no room for the title beside the button.
                small: MediaQuery.sizeOf(context).width >= 360,
                control: ext.checking
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                    : pending.isNotEmpty
                        ? FilledButton(onPressed: updating.isEmpty ? _updateAll : null, child: const Text('Update all'))
                        : OutlinedButton(onPressed: ext.repos.isEmpty ? null : () => ext.checkUpdates(manual: true), child: const Text('Check now')),
              ),
              if (problems.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  child: Text(problems.join('\n'), style: text.bodySmall?.copyWith(color: pal.s.error)),
                ),
              OptTile(options.firstWhere((o) => o.key == 'ext.updates')),
            ],
          );
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (pending.isNotEmpty) updatesSection,
            Section(
              title: 'Installed',
              trailing: MenuButton(Icons.add, 'Add extensions', _addMenu, label: 'Add'),
              children: [
                if (list.isEmpty)
                  FieldRow(
                    title: 'No extensions yet',
                    help: 'Extensions add sites to search and read. Add a repo from a link its author gives, or install one from a file',
                    control: FilledButton(onPressed: _addRepo, child: const Text('Add a repo…')),
                  ),
                for (final i in list)
                  FieldRow(
                    leading: ExtensionIcon(i.manifest, size: 40),
                    title: _name(i),
                    help: [_summary(i), if (pending[i.id] case final u?) 'Version ${u.entry.version} is out'].join(' · '),
                    small: true,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ExtensionPage(i.id))),
                    control: switch (pending[i.id]) {
                      _ when updating.contains(i.id) => const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
                      final u? => FilledButton.tonal(onPressed: () => _update(u), child: const Text('Update')),
                      null => const Icon(Icons.chevron_right),
                    },
                  ),
                if (list.isNotEmpty)
                  FieldRow(
                    title: 'Check all',
                    help: 'Tries every extension against its site on this device: lists, search, covers, pages, filters and its own tests',
                    small: true,
                    control: OutlinedButton(
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const CheckupScreen())),
                        child: const Text('Check')),
                  ),
              ],
            ),
            if (pending.isEmpty) updatesSection,
            Section(
              title: 'Repos',
              help: 'Where extensions come from. Anyone can publish one',
              trailing: TextButton.icon(onPressed: _addRepo, icon: const Icon(Icons.add_link, size: 18), label: const Text('Add')),
              children: [
                if (ext.repos.isEmpty) const FieldRow(title: 'No repos', help: 'Add one from a link its author gives', control: SizedBox()),
                for (final r in ext.repos)
                  FieldRow(
                    title: r.name,
                    help: '${r.url}\n${r.keys.isEmpty ? 'Not signed' : 'Signed, key ${r.keys.map(keyFingerprint).join(', ')}'}',
                    small: true,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RepoPage(r.url))),
                    control: Row(mainAxisSize: MainAxisSize.min, children: [
                      MenuButton(Icons.more_vert, 'More', () => [
                            MenuAct('Remove repo', () async {
                              if (await confirm(context, 'Remove ${r.name}?',
                                  'Extensions installed from it stay, but won\'t get updates.', ok: 'Remove', danger: true)) {
                                ext.removeRepo(r.url);
                              }
                            }, icon: Icons.delete_outline, danger: true),
                          ]),
                      const Icon(Icons.chevron_right),
                    ]),
                  ),
              ],
            ),
          ]);
        },
      );
}

/// Its own section when it's in the navigation, else Settings › Extensions.
void openExtensions() => app.settings.nav.contains('extensions') ? nav.go('extensions') : openSettings('Extensions');

/// Once for each set of updates: what was installed automatically, or what's waiting.
class ExtensionUpdateNotices {
  final BuildContext Function() context;
  ExtensionUpdateNotices(this.context);
  final _told = <String>{};

  void call() {
    final ext = app.extensions;
    String? message;
    var label = 'See';
    VoidCallback action = openExtensions;
    if (ext.justUpdated.isNotEmpty) {
      final names = ext.justUpdated;
      ext.justUpdated = [];
      message = 'Updated ${names.length <= 3 ? _and(names) : '${names.length} extensions'}';
    } else if (ext.updateMode == 'notify' && !ext.checking) {
      final p = ext.pending;
      final key = [for (final u in p) '${u.installed.id}@${u.entry.version}'].join(',');
      if (p.isEmpty || !_told.add(key)) return;
      message = p.length == 1 ? '${p.single.entry.name} ${p.single.entry.version} is out' : '${p.length} extension updates';
      label = p.length == 1 ? 'Update' : 'Update all';
      action = ext.updateAll;
    }
    final c = context();
    if (message == null || !c.mounted) return;
    ScaffoldMessenger.maybeOf(c)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 6),
        persist: false,
        action: SnackBarAction(label: label, onPressed: action),
      ));
  }
}

String _and(List<String> names) =>
    names.length == 1 ? names.single : '${names.take(names.length - 1).join(', ')} and ${names.last}';

String _name(Installed i) => '${i.manifest['name'] ?? i.id}';

String _from(Installed i) => i.dev != null
    ? 'Development: ${i.dev}'
    : i.repo != null
        ? 'From ${app.extensions.repos.where((r) => r.url == i.repo).firstOrNull?.name ?? i.repo}'
        : 'Installed from a file';

/// The site, the version, and anything wrong.
String _summary(Installed i) {
  final src = app.sources[i.id], err = app.extensions.errors[i.id];
  return [
    ?siteOf(i.manifest)?.host,
    i.version,
    if (err != null)
      'Not working: $err'
    else if (src is ExtensionSource && (src.ext.loginCookies.isNotEmpty || src.ext.loginSecrets.isNotEmpty))
      src.signedIn ? 'Signed in' : 'Not signed in',
  ].join(' · ');
}

String _sentTo(ExtensionSource src) => 'Hon only sends your sign-in to ${src.ext.hosts.join(' and ')}, encrypted';

/// What it is, and the way into it.
class _Header extends StatelessWidget {
  final Installed i;
  final ExtensionSource? running;
  final int inLibrary;
  const _Header(this.i, this.running, {required this.inLibrary});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final desc = '${i.manifest['description'] ?? ''}', site = siteOf(i.manifest), err = app.extensions.errors[i.id];
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 28),
      child: LayoutBuilder(builder: (context, box) {
        final narrow = box.maxWidth < 520;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            ExtensionIcon(i.manifest, size: narrow ? 56 : 72),
            SizedBox(width: narrow ? 14 : 18),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_name(i), style: (narrow ? text.titleLarge : text.headlineSmall)?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(
                  [?site?.host, 'Version ${i.version}', _from(i), if (inLibrary > 0) '$inLibrary in your library'].join(' · '),
                  style: text.bodyMedium?.copyWith(color: p.muted),
                ),
              ]),
            ),
          ]),
          if (desc.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(desc, style: text.bodyMedium),
          ],
          if (err != null) ...[
            const SizedBox(height: 10),
            Text('Not working: $err', style: text.bodyMedium?.copyWith(color: p.s.error)),
          ],
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final u in app.extensions.pending)
              if (u.installed.id == i.id)
                FilledButton.icon(
                  onPressed: () async {
                    try {
                      await app.extensions.update(u);
                    } on Exception catch (e) {
                      if (context.mounted) toast(context, '$e');
                    }
                  },
                  icon: const Icon(Icons.system_update_alt, size: 18),
                  label: Text('Update to ${u.entry.version}'),
                ),
            if (running != null && err == null)
              FilledButton.icon(
                onPressed: () => searchFor(FeedTab('', i.id, SearchQuery())),
                icon: const Icon(Icons.search, size: 18),
                label: Text('Search ${_name(i)}'),
              ),
            if (site != null)
              OutlinedButton.icon(
                onPressed: () => launchUrl(site, mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('Open site'),
              ),
          ]),
        ]);
      }),
    );
  }
}

class RepoPage extends StatefulWidget {
  final String url;
  const RepoPage(this.url, {super.key});
  @override
  State<RepoPage> createState() => _RepoPageState();
}

class _RepoPageState extends State<RepoPage> {
  late Future<Repo> repo = app.extensions.preview(widget.url);
  final busy = <String>{};

  Future<void> _install(Repo r, RepoEntry e) async {
    setState(() => busy.add(e.id));
    try {
      await app.extensions.install(e, r);
    } on RepoException catch (x) {
      if (mounted) toast(context, x.message);
    } on ExtensionException catch (x) {
      if (mounted) toast(context, x.message);
    } finally {
      if (mounted) setState(() => busy.remove(e.id));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Repo>(
        future: repo,
        builder: (context, snap) {
          final r = snap.data, desk = isDesktop(context);
          return Pane(
            title: r?.name ?? 'Repo',
            subtitle: widget.url,
            onBack: () => Navigator.of(context).maybePop(),
            actions: [BarAction(Icons.refresh, 'Reload', () => setState(() => repo = app.extensions.preview(widget.url)))],
            body: r == null
                ? Center(
                    child: snap.hasError
                        ? Padding(padding: const EdgeInsets.all(24), child: Text('${snap.error}', textAlign: TextAlign.center))
                        : const CircularProgressIndicator())
                : ListenableBuilder(
                    listenable: app.extensions,
                    builder: (context, _) => _Readable(desk: desk, children: [
                      Section(
                        help: r.signed ? 'Signed, key ${r.keys.map(keyFingerprint).join(', ')}' : 'Not signed',
                        children: [
                          if (r.extensions.isEmpty) const FieldRow(title: 'This repo is empty', control: SizedBox()),
                          for (final e in r.extensions) _entry(r, e),
                        ],
                      ),
                    ]),
                  ),
          );
        },
      );

  Widget _entry(Repo r, RepoEntry e) {
    final have = app.extensions.installed[e.id];
    final newer = have != null && compareVersions(e.version, have.version) > 0;
    return FieldRow(
      title: '${e.name} ${e.version}',
      leading: ExtensionIcon({'id': e.id, 'name': e.name, ...e.entry}, size: 40),
      help: [
        if (e.description != null) e.description!,
        if (have != null) newer ? 'Version ${have.version} installed' : 'Installed',
      ].join(' · '),
      small: true,
      control: busy.contains(e.id)
          ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
          : have == null
              ? FilledButton.tonal(onPressed: () => _install(r, e), child: const Text('Install'))
              : newer
                  ? FilledButton.tonal(onPressed: () => _install(r, e), child: const Text('Update'))
                  : const Icon(Icons.check),
    );
  }
}

class ExtensionPage extends StatefulWidget {
  final String id;
  const ExtensionPage(this.id, {super.key});
  @override
  State<ExtensionPage> createState() => _ExtensionPageState();
}

class _ExtensionPageState extends State<ExtensionPage> {
  Extensions get ext => app.extensions;

  @override
  void initState() {
    super.initState();
    // Whether this computer can show sign-in and check pages decides the buttons.
    checkDesktopWeb().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: ext,
        builder: (context, _) {
          final i = ext.installed[widget.id];
          final desk = isDesktop(context);
          if (i == null) {
            return Pane(title: 'Extension', onBack: () => Navigator.of(context).maybePop(), body: const EmptyState(Icons.extension_off_outlined, 'Not installed'));
          }
          final src = app.sources[i.id];
          final running = src is ExtensionSource ? src : null;
          final inLibrary = app.library.items.where((l) => l.gallery.source == i.id).length;
          return Pane(
            title: _name(i),
            onBack: () => Navigator.of(context).maybePop(),
            body: _Readable(desk: desk, children: [
              _Header(i, running, inLibrary: inLibrary),
              if (running != null && (running.ext.loginCookies.isNotEmpty || running.ext.loginSecrets.isNotEmpty)) _account(i, running),
              if (running != null && (i.manifest['browserCheck'] == true || running.ext.agents.isNotEmpty)) _browserCheck(running),
              if (_settings(i).isNotEmpty) Section(title: 'Settings', children: [for (final s in _settings(i)) _setting(i, s)]),
              Section(title: 'Search', children: [
                FieldRow(
                  title: 'Always add to searches',
                  help: 'Text added to every search on this site, in its own search syntax',
                  wide: true,
                  control: _TextSetting(key: ValueKey('append${i.id}'), value: i.append, onSave: (v) => ext.setAppend(i.id, v)),
                ),
              ]),
              if (running != null && running.filters.isNotEmpty)
                Section(
                  title: 'Default filters',
                  help: 'New searches start with these. Each search, tab or saved search can change them',
                  trailing: i.filters.isEmpty ? null : TextButton(onPressed: () => ext.resetDefaultFilters(i.id), child: const Text('Reset')),
                  children: [for (final f in running.filters) _filterDefault(i, f)],
                ),
              if (running != null) _tests(running),
              _reach(i),
              Section(children: [
                if (i.dev != null)
                  FieldRow(
                    title: 'Reloads from ${i.dev}',
                    help: 'Stop to keep the version loaded now',
                    control: OutlinedButton(onPressed: () => ext.stopDev(i.id), child: const Text('Stop')),
                  ),
                FieldRow(
                  title: 'Uninstall',
                  help: 'Also removes its sign-in, passwords and saved data',
                  control: OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                    onPressed: () async {
                      if (!await confirm(context, 'Uninstall ${_name(i)}?', 'Its sign-in, passwords and saved data go too. Downloaded galleries stay.',
                          ok: 'Uninstall', danger: true)) {
                        return;
                      }
                      await ext.uninstall(i.id);
                      if (context.mounted) Navigator.of(context).maybePop();
                    },
                    child: const Text('Uninstall…'),
                  ),
                ),
              ]),
            ]),
          );
        },
      );

  Widget _reach(Installed i) {
    final reach = Extension.reachOf(i.manifest), secret = Extension.hostsOf(i.manifest).toSet();
    final signs = i.manifest['login'] != null || Extension.secretKeysOf(i.manifest).isNotEmpty;
    return Section(
      title: 'Connects to',
      help: reach.isEmpty
          ? 'Nothing: Hon refuses every request it makes'
          : 'Hon refuses its requests to any other site. Images load from wherever the site sends them',
      children: [
        for (final h in reach)
          FieldRow(
            title: h,
            help: signs && secret.contains(h) ? 'And its subdomains. Gets your sign-in' : 'And its subdomains',
            control: const SizedBox(),
          ),
      ],
    );
  }

  Widget _account(Installed i, ExtensionSource src) {
    if (src.ext.loginCookies.isEmpty) return _keyAccount(i, src);
    final page = ((i.manifest['login'] as Map?)?['url']) as String?;
    final inApp = webLoginAvailable && page != null, names = src.ext.loginCookies.join(', ');
    Widget signIn({bool filled = false}) => filled
        ? FilledButton(onPressed: () => _webSignIn(src, page!), child: const Text('Sign in…'))
        : OutlinedButton(onPressed: () => _webSignIn(src, page!), child: const Text('Sign in…'));
    final paste = OutlinedButton(onPressed: () => _pasteCookies(src), child: const Text('Paste cookies…'));
    return Section(title: 'Account', help: _sentTo(src), children: [
      FieldRow(
        title: src.signedIn ? 'Signed in' : 'Not signed in',
        help: src.signedIn
            ? 'With the cookies $names'
            : inApp
                ? "On the site's own page, inside Hon"
                : 'Sign in on the site in your browser, then paste its cookies here ($names)',
        control: src.signedIn
            ? OutlinedButton(
                onPressed: () async {
                  if (await confirm(context, 'Sign out of ${src.name}?', 'Hon forgets its cookies for this site.', ok: 'Sign out')) {
                    src.ext.clearCookies();
                  }
                },
                child: const Text('Sign out'))
            : inApp
                ? signIn(filled: true)
                : FilledButton(onPressed: () => _pasteCookies(src), child: const Text('Paste cookies…')),
      ),
      if (src.signedIn)
        FieldRow(
          title: 'Sign in again',
          help: 'For another account, or when the site asks you to sign in again',
          control: Wrap(spacing: 8, runSpacing: 8, children: [if (inApp) signIn(), paste]),
        )
      else if (inApp)
        FieldRow(title: 'Paste cookies instead', help: 'From a browser where you are signed in ($names)', control: paste),
      if (page != null)
        FieldRow(
          title: 'Sign-in page',
          help: page,
          control: OutlinedButton(
              onPressed: () => launchUrl(Uri.parse(page), mode: LaunchMode.externalApplication), child: const Text('Open in browser')),
        ),
    ]);
  }

  /// Password settings, such as an API key.
  Widget _keyAccount(Installed i, ExtensionSource src) {
    final keys = src.ext.loginSecrets;
    final labels = [
      for (final k in keys) '${_settings(i).where((s) => s['key'] == k).firstOrNull?['label'] ?? k}',
    ].join(', ');
    return Section(title: 'Account', help: _sentTo(src), children: [
      FieldRow(
        title: src.signedIn ? 'Signed in' : 'Not signed in',
        help: src.signedIn ? 'With your $labels' : 'Fill in your $labels under Settings below',
        control: src.signedIn
            ? OutlinedButton(
                onPressed: () async {
                  if (await confirm(context, 'Sign out of ${src.name}?', 'Hon forgets your $labels.', ok: 'Sign out')) {
                    for (final k in keys) {
                      await ext.setSecret(i.id, k, '');
                    }
                  }
                },
                child: const Text('Sign out'))
            : const SizedBox(),
      ),
    ]);
  }

  Future<void> _webSignIn(ExtensionSource src, String page) async {
    final got = await webLogin(context,
        name: src.name, start: Uri.parse(page), hosts: src.ext.hosts, needed: src.ext.loginCookies);
    if (got == null || !mounted) return;
    if (got.values.every((l) => l.isEmpty)) return toast(context, 'The site gave no cookies yet. Nothing changed');
    _save(src, got);
  }

  /// Pass the check ahead of time, paste what a browser got, or forget it.
  Widget _browserCheck(ExtensionSource src) {
    final agents = src.ext.agents, host = src.ext.hosts.firstOrNull;
    return Section(
      title: 'Browser check',
      help: 'Some sites check that a browser is visiting (Cloudflare) before they answer. '
          '${webLoginAvailable ? 'Hon shows the check when one comes up, or pass it here.' : 'Pass it in your browser, then paste its cookie and User-Agent here.'}',
      children: [
        FieldRow(
          title: agents.isEmpty ? 'Not passed' : 'Passed for ${agents.keys.join(', ')}',
          help: [
            agents.isEmpty ? 'Nothing kept yet' : 'Requests there go as that browser: ${agents.values.first}',
            for (final e in (app.extensions.installed[src.id]?.checks ?? const <String, ({int? passed, int? lasted})>{}).entries)
              if (checkTimes(e.value) case final t?) '${e.key}: $t',
          ].join('\n'),
          control: Wrap(spacing: 8, runSpacing: 8, children: [
            if (host != null && webLoginAvailable)
              OutlinedButton(onPressed: () => _passCheck(src, host), child: Text(agents.isEmpty ? 'Pass it…' : 'Pass it again…'))
            else if (host != null)
              OutlinedButton(onPressed: () => _pasteCheck(src, host), child: const Text('Paste…')),
            if (agents.isNotEmpty)
              OutlinedButton(
                  onPressed: () {
                    for (final c in src.ext.cookies) {
                      if (!const ['cf_clearance', '__ddg2_', '__ddg1_'].contains(c['name'])) continue;
                      src.ext.addCookies('https://${c['domain']}/', [
                        {'name': c['name'], 'value': '', 'domain': c['domain'], 'path': c['path'], 'maxAge': 0},
                      ]);
                    }
                    for (final h in agents.keys) {
                      src.ext.setAgent(h, '');
                    }
                    setState(() {});
                  },
                  child: const Text('Forget')),
          ]),
        ),
      ],
    );
  }

  Future<void> _passCheck(ExtensionSource src, String host) async {
    final got = await browserCheck(context, name: src.name, url: Uri.https(host, '/'));
    if (got == null || !mounted) return;
    src.ext.addCookies('https://$host/', got.cookies);
    // For the whole domain the cookie covers, like checks met while browsing.
    for (final c in got.cookies) {
      final d = '${c['domain'] ?? ''}'.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
      if (d.contains('.') && host.endsWith('.$d')) src.ext.setAgent(d, got.userAgent);
    }
    src.ext.setAgent(host, got.userAgent);
    app.extensions.checkPassed(src.id, host);
    setState(() {});
    toast(context, 'Passed');
  }

  Future<void> _pasteCheck(ExtensionSource src, String host) async {
    final raw = await promptText(context, 'Paste cookies',
        lines: 3,
        ok: 'Next',
        help: 'Open $host in your browser and pass the check. Then, in Developer tools › Storage (or Application) › Cookies, '
            'copy cf_clearance as name=value');
    if (raw == null || !mounted) return;
    final cookies = parseCookiePaste(raw);
    if (cookies.isEmpty) return toast(context, 'No name=value pairs found');
    final ua = await promptText(context, "Your browser's User-Agent", ok: 'Use cookies',
        help: 'The site ties the cookie to it. In Developer tools › Console, type navigator.userAgent and copy the answer, without quotes');
    if (ua == null || ua.trim().isEmpty || !mounted) return;
    try {
      src.ext.addCookies('https://$host/', [
        for (final c in cookies.entries) {'name': c.key, 'value': c.value, 'domain': host, 'secure': true, 'maxAge': 365 * 86400},
      ]);
      src.ext.setAgent(host, ua.trim().replaceAll(RegExp(r'^"|"$'), ''));
    } on FormatException catch (e) {
      return toast(context, e.message);
    }
    setState(() {});
    toast(context, 'Saved');
  }

  Future<void> _pasteCookies(ExtensionSource src) async {
    final raw = await promptText(context, 'Paste cookies',
        lines: 4,
        ok: 'Use cookies',
        obscure: false,
        help: 'As name=value pairs, separated by ; or new lines. In a desktop browser: open the site signed in, '
            'then Developer tools › Storage (or Application) › Cookies. Needed: ${src.ext.loginCookies.join(', ')}');
    if (raw == null || !mounted) return;
    final cookies = parseCookiePaste(raw);
    if (cookies.isEmpty) return toast(context, 'No name=value pairs found');
    _save(src, {
      for (final h in src.ext.hosts)
        h: [for (final c in cookies.entries) {'name': c.key, 'value': c.value, 'domain': h, 'secure': true, 'maxAge': 365 * 86400}],
    });
  }

  void _save(ExtensionSource src, Map<String, List<Map<String, Object?>>> byHost) {
    try {
      for (final e in byHost.entries) {
        if (e.value.isNotEmpty) src.ext.addCookies('https://${e.key}/', e.value);
      }
    } on FormatException catch (e) {
      return toast(context, e.message);
    }
    final got = {for (final l in byHost.values) for (final c in l) c['name']};
    final missing = src.ext.loginCookies.where((n) => !got.contains(n)).toList();
    toast(context, missing.isEmpty ? 'Signed in to ${src.name}' : 'Saved, but still missing: ${missing.join(', ')}');
  }

  List<Map> _settings(Installed i) => [for (final s in (i.manifest['settings'] as List?) ?? const []) if (s is Map && s['key'] is String) s];

  Widget _setting(Installed i, Map s) {
    final key = s['key'] as String;
    return _field(i, s, i.settings.containsKey(key) ? i.settings[key] : s['default'], (v) => ext.setSettings(i.id, {...i.settings, key: v}));
  }

  Widget _filterDefault(Installed i, SearchFilter f) {
    final s = (i.manifest['filters'] as List).firstWhere((e) => e is Map && e['key'] == f.key) as Map;
    return _field(i, s, f.normalize(i.filters[f.key]) ?? f.fallback, (v) => ext.setDefaultFilter(i.id, f.key, v), prefix: 'filter');
  }

  /// A manifest setting or filter, edited in place.
  Widget _field(Installed i, Map s, Object? value, void Function(Object?) set, {String prefix = ''}) {
    final key = s['key'] as String, label = '${s['label'] ?? key}', help = '${s['help'] ?? ''}';
    switch (s['type']) {
      case 'password':
        final has = ext.hasSecret(i.id, key);
        return FieldRow(
          title: label,
          help: [if (help.isNotEmpty) help, has ? 'Saved in your keyring' : 'Not set'].join(' · '),
          control: Row(mainAxisSize: MainAxisSize.min, children: [
            if (has) TextButton(onPressed: () => ext.setSecret(i.id, key, ''), child: const Text('Clear')),
            OutlinedButton(
                onPressed: () async {
                  final v = await promptText(context, label, obscure: true, help: help);
                  if (v != null && v.trim().isNotEmpty) await ext.setSecret(i.id, key, v.trim());
                },
                child: Text(has ? 'Change…' : 'Set…')),
          ]),
        );
      case 'toggle':
        return FieldRow(title: label, help: help, small: true, control: AppSwitch(value: value == true, onChanged: set));
      case 'select':
        final opts = [for (final o in (s['options'] as List?) ?? const []) if (o is Map) o];
        final current = opts.where((o) => o['value'] == value).firstOrNull;
        return FieldRow(
          title: label,
          help: help,
          control: Builder(
            builder: (c) => OutlinedButton.icon(
              onPressed: () => showActions(c, [
                for (final o in opts) MenuAct('${o['label'] ?? o['value']}', () => set(o['value']), checked: o['value'] == value),
              ]),
              icon: const Icon(Icons.arrow_drop_down),
              iconAlignment: IconAlignment.end,
              label: Text('${current?['label'] ?? value ?? 'Choose'}'),
            ),
          ),
        );
      case 'multiselect':
        final opts = [for (final o in (s['options'] as List?) ?? const []) if (o is Map) o];
        final chosen = {...(value is List ? value : const [])};
        return FieldRow(
          title: label,
          help: help,
          wide: true,
          control: Wrap(spacing: 6, runSpacing: 6, children: [
            for (final o in opts)
              FilterChip(
                label: Text('${o['label'] ?? o['value']}'),
                selected: chosen.contains(o['value']),
                onSelected: (on) => set([
                  for (final x in opts)
                    if (x['value'] == o['value'] ? on : chosen.contains(x['value'])) x['value'],
                ]),
              ),
          ]),
        );
      default:
        final number = s['type'] == 'number';
        return FieldRow(
          title: label,
          help: help,
          wide: true,
          control: _TextSetting(
            key: ValueKey('$prefix${i.id}.$key'),
            value: value == null ? '' : '$value',
            number: number,
            onSave: (v) => set(number ? num.tryParse(v) : v),
          ),
        );
    }
  }

  Widget _tests(ExtensionSource src) => Section(title: 'Check', children: [
        FieldRow(
          title: 'Checkup',
          help: 'Tries the site on this device the way Hon uses it, then the extension\'s own tests. Uses the network',
          small: true,
          control: OutlinedButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CheckupScreen(only: [src.id]))),
              child: const Text('Check')),
        ),
      ]);
}

/// `a=1; b=2` or one pair per line, as copied from a browser.
Map<String, String> parseCookiePaste(String raw) {
  final out = <String, String>{};
  for (final part in raw.split(RegExp(r'[;\n]'))) {
    final i = part.indexOf('=');
    if (i <= 0) continue;
    final name = part.substring(0, i).trim(), value = part.substring(i + 1).trim();
    if (name.isNotEmpty && value.isNotEmpty && !name.contains(RegExp(r'\s'))) out[name] = value;
  }
  return out;
}

/// Saves on blur or Enter.
class _TextSetting extends StatefulWidget {
  final String value;
  final bool number;
  final ValueChanged<String> onSave;
  const _TextSetting({super.key, required this.value, required this.onSave, this.number = false});
  @override
  State<_TextSetting> createState() => _TextSettingState();
}

class _TextSettingState extends State<_TextSetting> {
  late final c = TextEditingController(text: widget.value);
  final focus = FocusNode();

  @override
  void initState() {
    super.initState();
    focus.addListener(() {
      if (!focus.hasFocus) _save();
    });
  }

  void _save() {
    if (c.text != widget.value) widget.onSave(c.text);
  }

  @override
  void dispose() {
    c.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: c,
        focusNode: focus,
        keyboardType: widget.number ? TextInputType.number : TextInputType.text,
        decoration: const InputDecoration(isDense: true),
        onSubmitted: (_) => _save(),
      );
}

/// Capped at a readable width, centered on wide screens.
class _Readable extends StatelessWidget {
  final bool desk;
  final List<Widget> children;
  const _Readable({required this.desk, required this.children});
  @override
  Widget build(BuildContext context) => WidthBuilder(builder: (context, width) {
        final pad = desk ? 28.0 : 16.0;
        final side = ((width - 900) / 2).clamp(pad, double.infinity);
        return ListView(padding: withBarRoom(context, EdgeInsets.fromLTRB(side, pad, side, pad)), children: children);
      });
}

/// "passed 2 h ago; the one before lasted about 1 day", so the user knows when to expect the next.
String? checkTimes(({int? passed, int? lasted}) c) {
  String span(Duration d) => d.inMinutes < 60
      ? '${d.inMinutes.clamp(1, 59)} min'
      : d.inHours < 48
          ? '${d.inHours} h'
          : '${d.inDays} days';
  final passed = c.passed == null ? null : DateTime.fromMillisecondsSinceEpoch(c.passed!);
  final ago = passed == null ? null : DateTime.now().difference(passed);
  final lasted = c.lasted == null ? null : 'about ${span(Duration(milliseconds: c.lasted!))}';
  if (ago == null) return lasted == null ? null : 'the last pass lasted $lasted';
  final when = ago.inMinutes < 1 ? 'just now' : '${span(ago)} ago';
  return lasted == null ? 'passed $when' : 'passed $when; the one before lasted $lasted';
}
