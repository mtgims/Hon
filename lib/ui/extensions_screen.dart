import 'dart:async';

import 'package:extension_engine/extension_engine.dart';
import 'package:file_selector/file_selector.dart' show XTypeGroup;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app.dart';
import '../core/fold.dart';
import '../core/links.dart';
import '../core/sync_keys.dart' show LinkCode;
import '../core/query.dart';
import '../core/settings.dart';
import '../core/l10n.dart';
import '../extensions/extension_source.dart';
import '../extensions/extensions.dart';
import '../extensions/protocol.dart';
import '../sources/source.dart';
import '../platform/pick_files.dart';
import 'browse.dart' show languageName;
import 'checkup_screen.dart';
import 'kit/kit.dart';
import 'extension_look.dart';
import 'settings_screen.dart';
import 'shell.dart';
import 'sync_page.dart' show linkFrom;
import 'tokens.dart';
import 'widgets.dart';
import 'navigation.dart';

/// Asks for a repo's link, or takes [url] from an "Add to Hon" link, shows what it holds and
/// adds it once confirmed, then opens its page. A repo already added just opens.
Future<void> addRepo(BuildContext context, [String? url]) async {
  url ??= await promptText(context, tr('Add a repo'), ok: tr('Continue'));
  if (url == null || url.trim().isEmpty || !context.mounted) return;
  final ext = app.extensions;
  final repo = await ext.preview(url);
  if (!context.mounted) return;
  if (!ext.repos.any((r) => r.url == repo.url.toString())) {
    final n = repo.extensions.length;
    final ok = await confirm(
      context,
      tr('Add {name}?', {'name': repo.name}),
      '${plural(n, '1 extension.', '{n} extensions.')} ${repo.signed ? tr('Signed, key {key}', {'key': repo.keys.map(keyFingerprint).join(', ')}) : tr('Not signed')}',
      ok: tr('Add'),
    );
    if (!ok || !context.mounted) return;
    ext.addRepo(repo);
  }
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RepoPage(repo.url.toString())));
}

/// A `hon://` link opened from outside (lib/core/links.dart).
Future<void> openLink(BuildContext context, String link) async {
  if (LinkCode.fromLink(link) case final code?) return linkFrom(context, code, LinkCode.addressesOf(link));
  final repo = repoFromLink(link);
  if (repo == null) return toast(context, tr("Hon can't open this link"));
  try {
    await addRepo(context, repo.toString());
  } on RepoException catch (e) {
    if (context.mounted) toast(context, e.message);
  } on Exception catch (e) {
    if (context.mounted) toast(context, tr("Couldn't open the repo: {error}", {'error': '$e'.replaceFirst('Exception: ', '')}));
  }
}

/// The same page as Settings › Extensions, as its own section.
class ExtensionsScreen extends StatelessWidget {
  const ExtensionsScreen({super.key});
  @override
  Widget build(BuildContext context) => SettingsLook(child: Builder(builder: _body));

  Widget _body(BuildContext context) => Pane(title: tr('Extensions'), body: const ExtensionsPage());
}

/// Scrolls by itself, building installed extensions as they're scrolled to. [heading] goes at
/// its top.
class ExtensionsPage extends StatefulWidget {
  final Widget? heading;
  const ExtensionsPage({super.key, this.heading});
  @override
  State<ExtensionsPage> createState() => _ExtensionsPageState();
}

class _ExtensionsPageState extends State<ExtensionsPage> {
  final updating = <String>{};
  var _find = '';

  Extensions get ext => app.extensions;

  @override
  void initState() {
    super.initState();
    // A check tells listeners at once, and this runs while the page is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(ext.checkIfDue(every: const Duration(minutes: 10))));
  }

  Future<void> _update(ExtensionUpdate u) => _guard(() async {
        void busy(bool on) => mounted ? setState(() => on ? updating.add(u.installed.id) : updating.remove(u.installed.id)) : null;
        busy(true);
        try {
          await ext.update(u, ask: askOk(context, busy));
        } finally {
          busy(false);
        }
      });

  Future<void> _updateAll() async {
    void busy(bool on) => mounted ? setState(() => on ? updating.addAll(ext.pending.map((u) => u.installed.id)) : updating.clear()) : null;
    busy(true);
    try {
      await ext.updateAll(ask: askOk(context, busy));
    } finally {
      busy(false);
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
    } on FormatException catch (e) {
      if (mounted) toast(context, e.message);
    } on Exception catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  Future<void> _addRepo() => _guard(() => addRepo(context));

  Future<void> _installFile() => _guard(() async {
        final bytes = await pickFile(
            type: XTypeGroup(
                label: tr('Hon extensions'),
                extensions: ['js', 'honx'],
                uniformTypeIdentifiers: ['com.netscape.javascript-source', 'public.zip-archive', 'public.data']));
        if (bytes == null) return;
        String id;
        try {
          id = await ext.installFile(bytes);
        } on OtherSource catch (o) {
          if (!mounted || !await confirmReplace(context, o.name)) return;
          id = await ext.installFile(bytes, replace: true);
        }
        if (mounted) toast(context, tr('Installed {name}', {'name': ext.installed[id]?.manifest['name'] ?? id}));
      });

  Future<void> _loadDev() => _guard(() async {
        final src = await promptText(context, tr('Load for development'), ok: tr('Load'),
            help: tr('A file, folder or link. Reloads when it changes'));
        if (src == null || src.trim().isEmpty) return;
        String id;
        try {
          id = await ext.loadDev(src.trim());
        } on OtherSource catch (o) {
          if (!mounted || !await confirmReplace(context, o.name)) return;
          id = await ext.loadDev(src.trim(), replace: true);
        }
        if (mounted) toast(context, tr('Loaded {name}', {'name': ext.installed[id]?.manifest['name'] ?? id}));
      });

  List<MenuAct> _addMenu() => [
        MenuAct(tr('Add a repo…'), _addRepo, icon: Icons.add_link),
        MenuAct(tr('Install from a file…'), _installFile, icon: Icons.file_open_outlined),
        MenuAct(tr('Load for development…'), _loadDev, icon: Icons.code),
        MenuAct(tr('Add a site…'), () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AddSiteScreen())),
            icon: Icons.add_box_outlined),
      ];

  /// Uninstall them all, or all in one language.
  List<MenuAct> _manyMenu(List<Installed> list) {
    final by = <String, List<String>>{};
    for (final i in list) {
      for (final l in [...?(i.manifest['languages'] as List?)]) {
        (by['$l'.toLowerCase()] ??= []).add(i.id);
      }
    }
    final langs = by.keys.toList()..sort((a, b) => languageName(a).compareTo(languageName(b)));
    final unlisted = [for (final i in list) if (i.unlisted) i.id];
    return [
      for (final r in ext.repos) MenuAct(tr('Install more from {name}', {'name': r.name}), () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RepoPage(r.url))), icon: Icons.inventory_2_outlined),
      if (ext.repos.isNotEmpty) const MenuAct.divider(),
      if (unlisted.isNotEmpty)
        MenuAct(plural(unlisted.length, 'Uninstall 1 no longer in its repo…', 'Uninstall {n} no longer in their repo…'), () => uninstallMany(context, unlisted),
            icon: Icons.playlist_remove, danger: true),
      MenuAct(tr('Uninstall all {n}…', {'n': list.length}), () => uninstallMany(context, [for (final i in list) i.id]), icon: Icons.delete_outline, danger: true),
      if (langs.length > 1) ...[
        MenuAct.header(tr('Uninstall all in')),
        for (final l in langs) MenuAct('${languageName(l)} (${by[l]!.length})…', () => uninstallMany(context, by[l]!), danger: true),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: ext,
        builder: (context, _) => WidthBuilder(builder: (context, width) {
          final pal = Palette(context), text = Theme.of(context).textTheme;
          final list = ext.installed.values.toList()..sort((a, b) => _name(a).toLowerCase().compareTo(_name(b).toLowerCase()));
          final pending = {for (final u in ext.pending) u.installed.id: u};
          final themeUps = ext.pendingThemes;
          final count = pending.length + themeUps.length;
          final problems = [
            for (final e in ext.checkFailed.entries) '${e.key}: ${e.value}',
            for (final e in ext.updateFailed.entries) tr("Couldn't update {name}: {error}", {'name': e.key, 'error': e.value}),
          ];
          final last = ext.lastChecked;
          final updatesSection = Section(
            title: tr('Updates', const {}, 'extensions'),
            children: [
              FieldRow(
                title: ext.checking
                    ? tr('Checking the repos…')
                    : count > 0
                        ? plural(count, '1 update', '{n} updates')
                        : last == null
                            ? tr('Not checked yet')
                            : tr('Up to date'),
                help: last == null || ext.repos.isEmpty ? '' : tr('Checked {when}', {'when': timeAgo(last)}),
                // A big app size leaves no room for the title beside the button.
                small: MediaQuery.sizeOf(context).width >= 360,
                control: ext.checking
                    ? const Spinner(size: 22)
                    : count > 0
                        ? FilledButton(onPressed: updating.isEmpty ? _updateAll : null, child: Text(tr('Update all')))
                        : OutlinedButton(onPressed: ext.repos.isEmpty ? null : () => ext.checkUpdates(manual: true), child: Text(tr('Check now'))),
              ),
              for (final t in themeUps)
                FieldRow(
                  title: tr('{name} theme {version}', {'name': t.installed.name, 'version': t.theme.version}),
                  help: [plural(ext.sitesOn(t.installed.id), 'For 1 site', 'For {n} sites'), if (ext.held.containsKey(t.installed.id)) tr('Needs your OK')].join(' · '),
                  control: FilledButton.tonal(
                      onPressed: updating.isEmpty ? () => _guard(() => ext.updateTheme(t, ask: askOk(context))) : null,
                      child: Text(tr('Update'))),
                ),
              if (problems.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  child: Text(problems.join('\n'), style: text.bodySmall?.copyWith(color: pal.s.error)),
                ),
              OptTile(options.firstWhere((o) => o.key == 'ext.updates')),
            ],
          );
          final repos = Section(
              title: tr('Repos'),
              trailing: TextButton.icon(onPressed: _addRepo, icon: const Icon(Icons.add_link, size: 18), label: Text(tr('Add'))),
              children: [
                if (ext.repos.isEmpty) FieldRow(title: tr('No repos'), control: SizedBox()),
                for (final r in ext.repos)
                  if ([for (final i in list) if (i.repo == r.url) i] case final from)
                    FieldRow(
                      leading: RepoIcons([for (final i in from) i.manifest]),
                      leadingWidth: 40,
                      title: r.name,
                      help: [repoPlace(r.url), from.isEmpty ? tr('Nothing installed') : plural(from.length, '1 installed', '{n} installed')].join(' · '),
                      small: true,
                      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RepoPage(r.url))),
                      control: Row(mainAxisSize: MainAxisSize.min, children: [
                        _Trust(signed: r.keys.isNotEmpty),
                        const SizedBox(width: 8),
                        const Icon(Icons.chevron_right),
                      ]),
                    ),
              ],
            );
          final beside = isDesktop(context) && width >= 1040, search = beside && list.length > 8, find = search ? fold(_find) : '';
          final found = find.isEmpty ? list : [for (final i in list) if (fold('${_name(i)} ${siteOf(i.manifest)?.host ?? ''}').contains(find)) i];
          // Rows one by one: there can be hundreds.
          final installed = LazySection(
              title: tr('Installed'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (search) Padding(padding: const EdgeInsets.only(right: Gaps.min), child: SearchBox(tr('Search extensions'), width: 240, onChanged: (v) => setState(() => _find = v.trim()))),
                MenuButton(Icons.add, tr('Add extensions'), _addMenu, label: tr('Add')),
                if (list.length > 1) MenuButton(Icons.more_horiz, tr('More'), () => _manyMenu(list)),
              ]),
              rows: list.isEmpty || find.isNotEmpty && found.isEmpty ? 1 : found.length + (find.isEmpty ? 1 : 0),
              row: (context, n) {
                if (list.isEmpty) {
                  return FieldRow(
                    title: tr('No extensions yet'),
                    control: FilledButton(onPressed: _addRepo, child: Text(tr('Add a repo…'))),
                  );
                }
                if (found.isEmpty) return FieldRow(title: tr('Nothing found'), control: const SizedBox());
                if (n == found.length) {
                  return FieldRow(
                    title: tr('Check all'),
                    small: true,
                    control: OutlinedButton(
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const CheckupScreen())),
                        child: Text(tr('Check'))),
                  );
                }
                final i = found[n];
                return FieldRow(
                    leading: ExtensionIcon(i.manifest, size: 40),
                    leadingWidth: 40,
                    title: _name(i),
                    help: [
                      _summary(i),
                      if (i.unlisted) _unlisted(i),
                      if (pending[i.id] case final u?) tr('Version {version} is out', {'version': u.entry.version}),
                      if (pending.containsKey(i.id) && ext.waitsForOk(i.id)) tr('Needs your OK'),
                    ].join(' · '),
                    small: true,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ExtensionPage(i.id))),
                    control: switch (pending[i.id]) {
                      _ when updating.contains(i.id) => const Spinner(size: 22),
                      final u? => FilledButton.tonal(onPressed: () => _update(u), child: Text(tr('Update'))),
                      null => const Icon(Icons.chevron_right),
                    },
                  );
              },
            );
          final padding = withBarRoom(context, settingsPadding(context));
          if (!beside) {
            return SectionList(padding: padding, maxWidth: 820, parts: [
              ?widget.heading,
              repos,
              if (pending.isNotEmpty) updatesSection,
              installed,
              if (pending.isEmpty) updatesSection,
            ]);
          }
          final columns = Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Flexible(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 820 + 24), child: SectionList(padding: padding.copyWith(right: 0), parts: [installed]))),
            SizedBox(
              width: 420 + 48,
              child: SingleChildScrollView(
                primary: false,
                padding: padding,
                child: Column(children: pending.isEmpty ? [repos, updatesSection] : [updatesSection, repos]),
              ),
            ),
          ]);
          final heading = widget.heading;
          if (heading == null) return columns;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(padding: settingsPadding(context).copyWith(bottom: 0), child: heading),
            Expanded(child: columns),
          ]);
        }),
      );
}

/// Asks before an update to a new major version, or one that lets an extension or theme connect to
/// more sites or read its sign-in cookies.
Future<bool> confirmUpdate(BuildContext context, NeedsOk w) => confirm(
      context,
      tr('Update {name}?', {'name': w.name}),
      [
        if (w.major != null) tr('Version {version} is a big change: what you have from it may stop working.', {'version': w.major}),
        if (w.hosts.isNotEmpty) tr('It would also connect to {hosts}.', {'hosts': w.hosts.join(', ')}),
        if (w.cookies.isNotEmpty) tr('It could read its sign-in cookies.'),
      ].join(' '),
      ok: tr('Update'),
      cancel: tr('Keep current'),
    );

/// Asks with [confirmUpdate] for an update that needs an OK. [busy], when given, is
/// turned off while the question is open: a spinner shows while it installs, not while it asks.
AskOk askOk(BuildContext context, [void Function(bool on)? busy]) => (w) async {
      busy?.call(false);
      final yes = context.mounted && await confirmUpdate(context, w);
      if (yes) busy?.call(true);
      return yes;
    };

/// Before code from somewhere else takes [name]'s place.
Future<bool> confirmReplace(BuildContext context, String name) =>
    confirm(context, tr('Replace {name}?', {'name': name}), tr('Its sign-in and saved data are removed.'), ok: tr('Replace'));

/// Its own section when it's in the navigation, else Settings › Extensions.
void openExtensions() => app.settings.nav.contains('extensions') ? nav.go('extensions') : openSettings('Extensions');

String _name(Installed i) => '${i.manifest['name'] ?? i.id}';

String _repoName(Installed i) => app.extensions.repos.where((r) => r.url == i.repo).firstOrNull?.name ?? '${i.repo}';

String _unlisted(Installed i) => tr('No longer in {name}', {'name': _repoName(i)});

String _from(Installed i) => i.dev != null
    ? tr('Development: {path}', {'path': i.dev})
    : i.unlisted
        ? _unlisted(i)
    : i.repo != null
        ? 'From ${_repoName(i)}'
        : i.theme != null
            ? tr('Added by you')
            : tr('Installed from a file');

/// The site, the version, and anything wrong.
String _summary(Installed i) {
  final src = app.sources[i.id], err = app.extensions.errors[i.id];
  return [
    ?siteOf(i.manifest)?.host,
    i.version,
    if (err != null)
      tr('Not working: {error}', {'error': err})
    else if (src is ExtensionSource && (src.ext.loginCookies.isNotEmpty || src.ext.loginSecrets.isNotEmpty))
      src.signedIn ? tr('Signed in') : tr('Not signed in'),
  ].join(' · ');
}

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
                  [?site?.host, tr('Version {version}', {'version': i.version}), _from(i), if (inLibrary > 0) tr('{n} in your library', {'n': inLibrary})].join(' · '),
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
            Text(tr('Not working: {error}', {'error': err}), style: text.bodyMedium?.copyWith(color: p.s.error)),
          ],
          const SizedBox(height: 16),
          Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
            for (final u in app.extensions.pending)
              if (u.installed.id == i.id)
                FilledButton.icon(
                  onPressed: () async {
                    try {
                      await app.extensions.update(u, ask: askOk(context));
                    } on Exception catch (e) {
                      if (context.mounted) toast(context, '$e');
                    }
                  },
                  icon: const Icon(Icons.system_update_alt, size: 18),
                  label: Text(tr('Update to {version}', {'version': u.entry.version})),
                ),
            if (running != null && err == null)
              FilledButton.icon(
                onPressed: () => searchFor(FeedTab('', i.id, SearchQuery())),
                icon: const Icon(Icons.search, size: 18),
                label: Text(tr('Search {site}', {'site': _name(i)})),
              ),
            if (site != null)
              OutlinedButton.icon(
                onPressed: () => launchUrl(site, mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: Text(tr('Open site')),
              ),
          ]),
        ]);
      }),
    );
  }
}

/// Where a repo lives, short enough for a row: a GitHub repo for its raw files, else the host.
String repoPlace(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return url;
  if (u.scheme == 'file') return tr('On this device');
  final s = u.pathSegments.where((p) => p.isNotEmpty).toList();
  if (u.host == 'raw.githubusercontent.com' && s.length >= 2) return 'github.com/${s[0]}/${s[1]}';
  if (const {'github.com', 'gitlab.com', 'codeberg.org'}.contains(u.host) && s.length >= 2) return '${u.host}/${s[0]}/${s[1]}';
  if (u.host.endsWith('.github.io') && s.isNotEmpty && s.first != 'index.json') return '${u.host}/${s.first}';
  return u.host;
}

/// Up to four of a repo's extension icons in one tile, like a folder of apps.
class RepoIcons extends StatelessWidget {
  final List<Map<String, Object?>> manifests;
  final double size;
  const RepoIcons(this.manifests, {super.key, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), shown = manifests.take(4).toList();
    final pad = size * .1, gap = size * .06, cell = (size - 2 * pad - gap) / 2;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        padding: EdgeInsets.all(pad),
        decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(size * .22)),
        child: shown.isEmpty
            ? Icon(Icons.inventory_2_outlined, size: size * .5, color: p.muted)
            : Wrap(spacing: gap, runSpacing: gap, children: [for (final m in shown) ExtensionIcon(m, size: cell)]),
      ),
    );
  }
}

/// Whether a repo is signed, at a glance.
class _Trust extends StatelessWidget {
  final bool signed;
  const _Trust({required this.signed});
  @override
  Widget build(BuildContext context) => Tooltip(
        message: signed ? tr('Signed') : tr('Not signed'),
        child: Icon(signed ? Icons.verified_user_outlined : Icons.gpp_maybe_outlined,
            size: 20, color: signed ? StatusColors.ok(context) : StatusColors.warn(context), semanticLabel: signed ? tr('Signed') : tr('Not signed')),
      );
}

/// A repo's page: its extensions' icons, where it is, whether it's signed, and what to do with it.
class _RepoHeader extends StatelessWidget {
  final Repo r;
  final String url;
  const _RepoHeader(this.r, this.url);

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme, ext = app.extensions;
    final added = ext.repos.where((x) => x.url == r.url.toString()).firstOrNull;
    final have = r.extensions.where((e) => ext.installed.containsKey(e.id)).length + ext.leftBy(r).length, n = r.extensions.length;
    final trustColor = r.signed ? StatusColors.ok(context) : StatusColors.warn(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 28),
      child: LayoutBuilder(builder: (context, box) {
        final narrow = box.maxWidth < 520;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            RepoIcons([for (final e in r.extensions) {'id': e.id, 'name': e.name, ...e.entry}], size: narrow ? 56 : 72),
            SizedBox(width: narrow ? 14 : 18),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(r.name, style: (narrow ? text.titleLarge : text.headlineSmall)?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(
                  [repoPlace(url), plural(n, '1 extension', '{n} extensions'), if (have > 0) plural(have, '1 installed', '{n} installed')].join(' · '),
                  style: text.bodyMedium?.copyWith(color: p.muted),
                ),
              ]),
            ),
          ]),
          const SizedBox(height: 14),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(r.signed ? Icons.verified_user_outlined : Icons.gpp_maybe_outlined, size: 18, color: trustColor),
            const SizedBox(width: 8),
            Expanded(
              child: r.signed
                  ? Text.rich(TextSpan(children: [
                      TextSpan(text: tr('Signed'), style: TextStyle(color: trustColor, fontWeight: FontWeight.w600)),
                      TextSpan(text: ' · ${tr('key {key}', {'key': r.keys.map(keyFingerprint).join(', ')})}', style: TextStyle(color: p.muted)),
                    ]), style: text.bodyMedium)
                  : Text(tr('Not signed: whoever runs the site that hosts it can change the code you run'),
                      style: text.bodyMedium?.copyWith(color: trustColor)),
            ),
          ]),
          const SizedBox(height: 16),
          Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: url));
                if (context.mounted) toast(context, tr('Link copied'));
              },
              icon: const Icon(Icons.link, size: 18),
              label: Text(tr('Copy link')),
            ),
            if (added != null)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                onPressed: () async {
                  if (!await confirm(context, tr('Remove {name}?', {'name': added.name}), tr('Extensions installed from it stay, but won’t get updates.'),
                      ok: tr('Remove'), danger: true)) {
                    return;
                  }
                  ext.removeRepo(added.url);
                  if (context.mounted) Navigator.of(context).maybePop();
                },
                icon: const Icon(Icons.delete_outline, size: 18),
                label: Text(tr('Remove repo…')),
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

/// The languages a repo lists for an extension, else those of the installed copy.
List<String> entryLanguages(RepoEntry e) {
  return _languages(e.entry['languages'] is List ? e.entry : app.extensions.installed[e.id]?.manifest);
}

List<String> _languages(Map<String, Object?>? manifest) =>
    [for (final x in (manifest?['languages'] is List ? manifest!['languages'] as List : const [])) '$x'.toLowerCase()];

/// Asks once for all of them, naming them, then uninstalls each.
Future<void> uninstallMany(BuildContext context, List<String> ids) async {
  final ext = app.extensions;
  final names = [for (final id in ids) '${ext.installed[id]?.manifest['name'] ?? id}'];
  if (names.isEmpty) return;
  final one = names.length == 1;
  if (!await confirm(
      context,
      one ? tr('Uninstall {name}?', {'name': names.single}) : tr('Uninstall {n} extensions?', {'n': names.length}),
      '${one ? '' : '${listed(names)}.\n\n'}${tr('Their sign-ins, passwords and saved data go too. Downloads stay.')}',
      ok: tr('Uninstall'),
      danger: true)) {
    return;
  }
  for (final id in ids) {
    await ext.uninstall(id);
  }
  if (context.mounted) toast(context, one ? tr('Uninstalled {name}', {'name': names.single}) : tr('Uninstalled {n} extensions', {'n': names.length}));
}

Map<String, String> get _shows => {'all': tr('All', const {}, 'extensions'), 'installed': tr('Installed'), 'missing': tr('Not installed'), 'updates': tr('Updates', const {}, 'extensions')};

class _RepoPageState extends State<RepoPage> {
  late Future<Repo> repo = app.extensions.preview(widget.url);
  final busy = <String>{};

  /// '' for all, '-' for those that name none.
  String lang = '';
  String show = 'all';

  /// Whether adult-only extensions are listed though the user hides adult content.
  bool adult = false;

  bool _hidden(RepoEntry e) => !adult && e.entry['adult'] == true && !app.extensions.installed.containsKey(e.id) && app.settings.hidesAdult;

  /// While installing several: how far it got, and whether to stop after the current one.
  ({int done, int of})? bulk;
  bool stop = false;

  Future<bool> _install(Repo r, RepoEntry e, {bool replace = false}) async {
    var done = false;
    void spin(bool on) => mounted ? setState(() => on ? busy.add(e.id) : busy.remove(e.id)) : null;
    try {
      spin(true);
      try {
        done = await app.extensions.install(e, r, replace: replace, ask: askOk(context, spin));
      } finally {
        spin(false);
      }
    } on RepoException catch (x) {
      if (mounted) toast(context, '${e.name}: ${x.message}');
    } on ExtensionException catch (x) {
      if (mounted) toast(context, '${e.name}: ${x.message}');
    } catch (x) {
      // Anything else (a full disk) too, or "Install all" stopped there with its buttons off.
      if (mounted) toast(context, '${e.name}: $x');
    }
    return done;
  }

  Future<void> _installAll(Repo r, List<RepoEntry> list) async {
    setState(() {
      stop = false;
      bulk = (done: 0, of: list.length);
    });
    var ok = 0;
    for (final (n, e) in list.indexed) {
      if (stop || !mounted) break;
      setState(() => bulk = (done: n, of: list.length));
      if (await _install(r, e)) ok++;
    }
    if (!mounted) return;
    setState(() => bulk = null);
    toast(context, ok == list.length ? plural(ok, 'Installed 1', 'Installed {n}') : tr('Installed {done} of {n}', {'done': ok, 'n': list.length}));
  }

  bool _shown(RepoEntry e) {
    final have = app.extensions.installed[e.id], langs = entryLanguages(e);
    final langOk = lang == '' || (lang == '-' ? langs.isEmpty : langs.contains(lang));
    return langOk &&
        switch (show) {
          'installed' => have != null,
          'missing' => have == null,
          'updates' => have != null && compareVersions(e.version, have.version) > 0,
          _ => true,
        };
  }

  /// Installed from here, but no longer listed.
  List<Installed> _left(Repo r) => [
        if (show == 'all' || show == 'installed')
          for (final i in app.extensions.leftBy(r))
            if (_languages(i.manifest) case final langs when lang == '' || (lang == '-' ? langs.isEmpty : langs.contains(lang))) i,
      ]..sort((a, b) => _name(a).toLowerCase().compareTo(_name(b).toLowerCase()));

  @override
  Widget build(BuildContext context) => SettingsLook(child: Builder(builder: _body));

  Widget _body(BuildContext context) => FutureBuilder<Repo>(
        future: repo,
        builder: (context, snap) {
          final r = snap.data;
          return Pane(
            title: r?.name ?? tr('Repo'),
            onBack: () => Navigator.of(context).maybePop(),
            actions: [BarAction(Icons.refresh, tr('Reload'), () => setState(() => repo = app.extensions.preview(widget.url)))],
            body: r == null
                ? Center(
                    child: snap.hasError
                        ? Padding(padding: const EdgeInsets.all(24), child: Text('${snap.error}', textAlign: TextAlign.center))
                        : const Spinner())
                : ListenableBuilder(
                    listenable: Listenable.merge([app.extensions, app.settings.part('bl.')]),
                    builder: (context, _) {
                      final match = r.extensions.where(_shown).toList(), left = _left(r);
                      final shown = [for (final e in match) if (!_hidden(e)) e], hidden = match.length - shown.length;
                      // Rows one by one: a repo can list hundreds.
                      return _Readable(children: [
                        _RepoHeader(r, widget.url),
                        _filters(r),
                        _actions(r, shown, left),
                        if (left.isNotEmpty) LazySection(title: tr('No longer in this repo'), rows: left.length, row: (_, i) => _leftRow(left[i])),
                        if (match.isEmpty && left.isEmpty)
                          Section(children: [FieldRow(title: r.extensions.isEmpty ? tr('This repo is empty') : tr('None match'), control: SizedBox())]),
                        LazySection(rows: shown.length, row: (_, i) => _entry(r, shown[i])),
                        if (hidden > 0)
                          Center(
                            child: TextButton(
                              onPressed: () => setState(() => adult = true),
                              child: Text(plural(hidden, '1 adult extension hidden · Show', '{n} adult extensions hidden · Show')),
                            ),
                          ),
                      ]);
                    },
                  ),
          );
        },
      );

  Widget _filters(Repo r) {
    final count = <String, int>{};
    var none = 0;
    for (final l in [for (final e in r.extensions) entryLanguages(e), for (final i in app.extensions.leftBy(r)) _languages(i.manifest)]) {
      if (l.isEmpty) none++;
      for (final x in l) {
        count[x] = (count[x] ?? 0) + 1;
      }
    }
    // The languages picked in Browse first.
    final mine = app.settings.browseLanguages.map((l) => l.toLowerCase()).toSet();
    final langs = count.keys.toList()
      ..sort((a, b) => mine.contains(a) != mine.contains(b) ? (mine.contains(a) ? -1 : 1) : languageName(a).compareTo(languageName(b)));
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
        if (langs.isNotEmpty)
          Builder(
            builder: (b) => TextButton.icon(
              icon: const Icon(Icons.translate, size: 18),
              label: Text(lang == '' ? tr('All languages') : lang == '-' ? tr('No language given') : languageName(lang)),
              onPressed: () => showActions(b, [
                MenuAct.header(tr('Show extensions in')),
                MenuAct(tr('All languages ({n})', {'n': r.extensions.length}), () => setState(() => lang = ''), checked: lang == ''),
                for (final l in langs) MenuAct('${languageName(l)} (${count[l]})', () => setState(() => lang = l), checked: lang == l),
                if (none > 0) MenuAct(tr('No language given ({n})', {'n': none}), () => setState(() => lang = '-'), checked: lang == '-'),
              ]),
            ),
          ),
        Builder(
          builder: (b) => TextButton.icon(
            icon: const Icon(Icons.filter_list, size: 18),
            label: Text(_shows[show]!),
            onPressed: () => showActions(b, [
              MenuAct.header(tr('Show')),
              for (final MapEntry(:key, :value) in _shows.entries) MenuAct(value, () => setState(() => show = key), checked: show == key),
            ]),
          ),
        ),
      ]),
    );
  }

  /// Install, update or uninstall everything the filters show.
  Widget _actions(Repo r, List<RepoEntry> shown, List<Installed> left) {
    final ext = app.extensions;
    final missing = [for (final e in shown) if (!ext.installed.containsKey(e.id)) e];
    final newer = [
      for (final e in shown)
        if (ext.installed[e.id] case final i? when compareVersions(e.version, i.version) > 0 && ext.sameSource(e.id, r)) e
    ];
    final have = [for (final e in shown) if (ext.installed.containsKey(e.id)) e.id, for (final i in left) i.id];
    final b = bulk;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 14),
      child: b != null
          ? Row(children: [
              const Spinner(size: 18),
              const SizedBox(width: 12),
              Expanded(child: Text(stop ? tr('Stopping after this one…') : tr('Installing {at} of {n}…', {'at': b.done + 1, 'n': b.of}))),
              TextButton(onPressed: stop ? null : () => setState(() => stop = true), child: Text(tr('Stop'))),
            ])
          : Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
              if (missing.isNotEmpty)
                FilledButton.icon(
                  onPressed: busy.isEmpty ? () => _installAll(r, missing) : null,
                  icon: const Icon(Icons.download_outlined, size: 18),
                  label: Text(missing.length == shown.length ? tr('Install all {n}', {'n': missing.length}) : tr('Install {n} more', {'n': missing.length})),
                ),
              if (newer.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: busy.isEmpty ? () => _installAll(r, newer) : null,
                  icon: const Icon(Icons.system_update_alt, size: 18),
                  label: Text(tr('Update {n}', {'n': newer.length})),
                ),
              if (have.isNotEmpty)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                  onPressed: busy.isEmpty ? () => uninstallMany(context, have) : null,
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: Text(plural(have.length, 'Uninstall 1…', 'Uninstall {n}…')),
                ),
            ]),
    );
  }

  Future<void> _replace(Repo r, RepoEntry e) async {
    final name = '${app.extensions.installed[e.id]?.manifest['name'] ?? e.name}';
    if (await confirmReplace(context, name) && mounted) await _install(r, e, replace: true);
  }

  Widget _leftRow(Installed i) => FieldRow(
        title: _name(i),
        leading: ExtensionIcon(i.manifest, size: 40),
        leadingWidth: 40,
        help: _summary(i),
        small: true,
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ExtensionPage(i.id))),
        control: const Icon(Icons.chevron_right),
      );

  Widget _entry(Repo r, RepoEntry e) {
    final have = app.extensions.installed[e.id];
    final other = have != null && !app.extensions.sameSource(e.id, r);
    final newer = have != null && !other && compareVersions(e.version, have.version) > 0;
    final langs = entryLanguages(e);
    return FieldRow(
      title: e.name,
      leading: ExtensionIcon({'id': e.id, 'name': e.name, ...e.entry}, size: 40),
      leadingWidth: 40,
      help: [
        e.version,
        if (other)
          tr('{version} installed from elsewhere', {'version': have.version})
        else if (have != null)
          newer ? tr('{version} installed', {'version': have.version}) : tr('Installed', const {}, 'one'),
        if (langs.isNotEmpty) langs.length == 1 ? languageName(langs.single) : tr('{n} languages', {'n': langs.length}),
        ?e.description,
      ].join(' · '),
      helpLines: 2,
      small: true,
      onTap: have == null ? null : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ExtensionPage(e.id))),
      control: busy.contains(e.id)
          ? const Spinner(size: 22)
          : have == null
              ? FilledButton.tonal(onPressed: bulk == null ? () => _install(r, e) : null, child: Text(tr('Install')))
              : other
                  ? OutlinedButton(onPressed: bulk == null ? () => _replace(r, e) : null, child: Text(tr('Replace')))
                  : newer
                      ? FilledButton.tonal(onPressed: bulk == null ? () => _install(r, e) : null, child: Text(tr('Update')))
                      : const Icon(Icons.chevron_right),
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
    app.web.look().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) => SettingsLook(child: Builder(builder: _body));

  Widget _body(BuildContext context) => ListenableBuilder(
        listenable: ext,
        builder: (context, _) {
          final i = ext.installed[widget.id];
          if (i == null) {
            return Pane(title: tr('Extension'), onBack: () => Navigator.of(context).maybePop(), body: EmptyState(Icons.extension_off_outlined, tr('Not installed')));
          }
          final src = app.sources[i.id];
          final running = src is ExtensionSource ? src : null;
          final inLibrary = app.library.items.where((l) => l.gallery.source == i.id).length;
          return Pane(
            title: _name(i),
            onBack: () => Navigator.of(context).maybePop(),
            body: _Readable(children: [
              _Header(i, running, inLibrary: inLibrary),
              if (running != null && (running.ext.loginCookies.isNotEmpty || running.ext.loginSecrets.isNotEmpty)) _account(i, running),
              if (running != null && (i.manifest['browserCheck'] == true || running.ext.agents.isNotEmpty)) _browserCheck(running),
              if (i.theme != null) _site(i),
              if (_settings(i).isNotEmpty) Section(title: tr('Settings'), children: [for (final s in _settings(i)) _setting(i, s)]),
              Section(title: tr('Search'), children: [
                FieldRow(
                  title: tr('Always add to searches'),
                  wide: true,
                  control: _TextSetting(key: ValueKey('append${i.id}'), value: i.append, onSave: (v) => ext.setAppend(i.id, v)),
                ),
              ]),
              if (running != null && running.filters.isNotEmpty)
                Section(
                  title: tr('Default filters'),
                  trailing: i.filters.isEmpty ? null : TextButton(onPressed: () => ext.resetDefaultFilters(i.id), child: Text(tr('Reset'))),
                  children: [for (final f in running.filters) _filterDefault(i, f)],
                ),
              if (running != null) _tests(running),
              _reach(i),
              Section(children: [
                if (i.dev != null)
                  FieldRow(
                    title: tr('Reloads from {path}', {'path': i.dev}),
                    control: OutlinedButton(onPressed: () => ext.stopDev(i.id), child: Text(tr('Stop'))),
                  ),
                if (i.previous case final was? when i.dev == null)
                  _version(was, i.version, name: _name(i), help: '', go: () => ext.goBack(i.id)),
                if (ext.themes[i.theme] case final t?)
                  if (t.previous case final was?)
                    _version(was, t.version, name: tr('{name} theme', {'name': t.name}), help: plural(ext.sitesOn(t.id), 'For 1 site', 'For {n} sites'), go: () async {
                      final n = ext.sitesOn(t.id);
                      if (n > 1 &&
                          !await confirm(context, tr('Change {n} sites?', {'n': n}), tr('All of them use the theme {name}.', {'name': t.name}), ok: tr('Change all'))) {
                        return;
                      }
                      await ext.goBackTheme(t.id);
                    }),
                FieldRow(
                  title: tr('Uninstall'),
                  control: OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                    onPressed: () async {
                      if (!await confirm(context, tr('Uninstall {name}?', {'name': _name(i)}), tr('Its sign-in, passwords and saved data go too. Downloads stay.'),
                          ok: tr('Uninstall'), danger: true)) {
                        return;
                      }
                      await ext.uninstall(i.id);
                      if (context.mounted) Navigator.of(context).maybePop();
                    },
                    child: Text(tr('Uninstall…')),
                  ),
                ),
              ]),
            ]),
          );
        },
      );

  /// The other version kept of [name], and the way to it.
  Widget _version(PreviousVersion other, String now, {required String name, required String help, required Future<void> Function() go}) {
    final back = compareVersions(other.version, now) < 0;
    return FieldRow(
      title: tr('{name} {version}', {'name': name, 'version': other.version}),
      help: help,
      small: MediaQuery.sizeOf(context).width >= 360,
      control: OutlinedButton(
        onPressed: () async {
          try {
            await go();
          } on Exception catch (e) {
            if (mounted) toast(context, '$e');
          }
        },
        child: Text(back ? tr('Go back') : tr('Update')),
      ),
    );
  }

  /// A site on a theme: its address and the theme's fields, which the user may change.
  Widget _site(Installed i) {
    final theme = ext.themes[i.theme];
    final config = i.siteConfig;
    return Section(
      title: tr('Site'),
      trailing: i.overrides.isEmpty ? null : TextButton(onPressed: () => _override(i, {}), child: Text(tr('Reset'))),
      children: [
        _field(i, {'key': 'site', 'type': 'text', 'label': tr('Address')}, config['site'], (v) => _override(i, {...i.overrides, 'site': v}), prefix: 'site'),
        for (final f in theme?.fields ?? const <Map<String, Object?>>[])
          _field(i, f, config.containsKey(f['key']) ? config[f['key']] : f['default'], (v) => _override(i, {...i.overrides, '${f['key']}': v}), prefix: 'site'),
        FieldRow(
          title: tr('Theme'),
          help: theme == null ? tr('Missing; install it again') : '${theme.name} ${theme.version}',
          control: const SizedBox(),
        ),
      ],
    );
  }

  Future<void> _override(Installed i, Map<String, Object?> overrides) async {
    final site = overrides['site'];
    if (site is String && !RegExp(r'^https://[^/\s]+').hasMatch(site.trim())) {
      return toast(context, tr('The address must start with https://'));
    }
    try {
      await ext.setSiteOverrides(i.id, {for (final e in overrides.entries) e.key: e.value is String ? (e.value as String).trim() : e.value});
    } on ExtensionException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  Widget _reach(Installed i) {
    final reach = Extension.reachOf(i.manifest), secret = Extension.hostsOf(i.manifest).toSet();
    final signs = i.manifest['login'] != null || Extension.secretKeysOf(i.manifest).isNotEmpty;
    return Section(
      title: tr('Connects to'),
      children: [
        if (reach.isEmpty) FieldRow(title: tr('Nothing'), control: SizedBox()),
        for (final h in reach)
          FieldRow(
            title: h,
            help: signs && secret.contains(h) ? tr('Gets your sign-in') : '',
            control: const SizedBox(),
          ),
      ],
    );
  }

  Widget _account(Installed i, ExtensionSource src) {
    if (src.ext.loginCookies.isEmpty) return _keyAccount(i, src);
    final page = ((i.manifest['login'] as Map?)?['url']) as String?;
    final inApp = app.web.missing == null && page != null;
    Widget signIn({bool filled = false}) => filled
        ? FilledButton(onPressed: () => _webSignIn(src, page!), child: Text(tr('Sign in…')))
        : OutlinedButton(onPressed: () => _webSignIn(src, page!), child: Text(tr('Sign in…')));
    final paste = OutlinedButton(onPressed: () => _pasteCookies(src), child: Text(tr('Paste cookies…')));
    return Section(title: tr('Account'), children: [
      FieldRow(
        title: src.signedIn ? tr('Signed in') : tr('Not signed in'),
        control: src.signedIn
            ? OutlinedButton(
                onPressed: () async {
                  if (await confirm(context, tr('Sign out of {site}?', {'site': src.name}), tr('Hon forgets its cookies for this site.'), ok: tr('Sign out'))) {
                    src.ext.clearCookies();
                  }
                },
                child: Text(tr('Sign out')))
            : inApp
                ? signIn(filled: true)
                : FilledButton(onPressed: () => _pasteCookies(src), child: Text(tr('Paste cookies…'))),
      ),
      if (src.signedIn)
        FieldRow(
          title: tr('Sign in again'),
          control: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [if (inApp) signIn(), paste]),
        )
      else if (inApp)
        FieldRow(title: tr('Paste cookies instead'), control: paste),
      if (page != null)
        FieldRow(
          title: tr('Sign-in page'),
          control: OutlinedButton(
              onPressed: () => launchUrl(Uri.parse(page), mode: LaunchMode.externalApplication), child: Text(tr('Open in browser'))),
        ),
    ]);
  }

  /// Password settings, such as an API key.
  Widget _keyAccount(Installed i, ExtensionSource src) {
    final keys = src.ext.loginSecrets;
    final labels = [
      for (final k in keys) '${_settings(i).where((s) => s['key'] == k).firstOrNull?['label'] ?? k}',
    ].join(', ');
    return Section(title: tr('Account'), children: [
      FieldRow(
        title: src.signedIn ? tr('Signed in') : tr('Not signed in'),
        help: src.signedIn ? '' : tr('Set your {fields} below', {'fields': labels}),
        control: src.signedIn
            ? OutlinedButton(
                onPressed: () async {
                  if (await confirm(context, tr('Sign out of {site}?', {'site': src.name}), tr('Hon forgets your {fields}.', {'fields': labels}), ok: tr('Sign out'))) {
                    for (final k in keys) {
                      await ext.setSecret(i.id, k, '');
                    }
                  }
                },
                child: Text(tr('Sign out')))
            : const SizedBox(),
      ),
    ]);
  }

  Future<void> _webSignIn(ExtensionSource src, String page) async {
    final got = await app.web.signIn(name: src.name, start: Uri.parse(page), hosts: src.ext.hosts, needed: src.ext.loginCookies);
    if (got == null || !mounted) return;
    if (got.values.every((l) => l.isEmpty)) return toast(context, tr('The site gave no cookies yet. Nothing changed'));
    _save(src, got);
  }

  /// Pass the check ahead of time, paste what a browser got, or forget it.
  Widget _browserCheck(ExtensionSource src) {
    final agents = src.ext.agents, host = src.ext.hosts.firstOrNull;
    return Section(
      title: tr('Browser check'),
      children: [
        FieldRow(
          title: agents.isEmpty ? tr('Not passed') : tr('Passed for {names}', {'names': agents.keys.join(', ')}),
          help: [
            for (final e in (app.extensions.installed[src.id]?.checks ?? const <String, ({int? passed, int? lasted})>{}).entries)
              if (checkTimes(e.value) case final t?) '${e.key}: $t',
          ].join('\n'),
          control: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
            if (host != null && app.web.missing == null)
              OutlinedButton(onPressed: () => _passCheck(src, host), child: Text(agents.isEmpty ? tr('Pass it…') : tr('Pass it again…')))
            else if (host != null)
              OutlinedButton(onPressed: () => _pasteCheck(src, host), child: Text(tr('Paste…'))),
            if (agents.isNotEmpty)
              OutlinedButton(
                  onPressed: () {
                    for (final c in src.ext.cookies) {
                      if (!passCookies.contains(c['name'])) continue;
                      src.ext.addCookies('https://${c['domain']}/', [
                        {'name': c['name'], 'value': '', 'domain': c['domain'], 'path': c['path'], 'maxAge': 0},
                      ]);
                    }
                    for (final h in agents.keys) {
                      src.ext.setAgent(h, '');
                    }
                    setState(() {});
                  },
                  child: Text(tr('Forget'))),
          ]),
        ),
      ],
    );
  }

  Future<void> _passCheck(ExtensionSource src, String host) async {
    final got = await app.web.showCheck(name: src.name, url: Uri.https(host, '/'), plain: src.ext.manifest['plainBrowser'] == true);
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
    toast(context, tr('Passed'));
  }

  Future<void> _pasteCheck(ExtensionSource src, String host) async {
    final raw = await promptText(context, tr('Paste cookies'),
        lines: 3,
        ok: tr('Next'),
        help: tr('cf_clearance=… from {host}, via Developer tools › Cookies', {'host': host}));
    if (raw == null || !mounted) return;
    final cookies = parseCookiePaste(raw);
    if (cookies.isEmpty) return toast(context, tr('No name=value pairs found'));
    final ua = await promptText(context, tr("Your browser's User-Agent"), ok: tr('Use cookies'),
        help: tr('navigator.userAgent in Developer tools › Console'));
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
    toast(context, tr('Saved'));
  }

  Future<void> _pasteCookies(ExtensionSource src) async {
    final raw = await promptText(context, tr('Paste cookies'),
        lines: 4,
        ok: tr('Use cookies'),
        obscure: false,
        help: tr('name=value pairs. Needed: {names}', {'names': src.ext.loginCookies.join(', ')}));
    if (raw == null || !mounted) return;
    final cookies = parseCookiePaste(raw);
    if (cookies.isEmpty) return toast(context, tr('No name=value pairs found'));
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
    toast(context, missing.isEmpty ? tr('Signed in to {site}', {'site': src.name}) : tr('Saved, but still missing: {names}', {'names': missing.join(', ')}));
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
          help: [if (help.isNotEmpty) help, has ? tr('Saved in your keyring') : tr('Not set')].join(' · '),
          control: Row(mainAxisSize: MainAxisSize.min, children: [
            if (has) TextButton(onPressed: () => ext.setSecret(i.id, key, ''), child: Text(tr('Clear'))),
            OutlinedButton(
                onPressed: () async {
                  final v = await promptText(context, label, obscure: true, help: help);
                  if (v != null && v.trim().isNotEmpty) await ext.setSecret(i.id, key, v.trim());
                },
                child: Text(has ? tr('Change…') : tr('Set…'))),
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
              label: Text('${current?['label'] ?? value ?? tr('Choose')}'),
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
          control: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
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

  Widget _tests(ExtensionSource src) => Section(title: tr('Check'), children: [
        FieldRow(
          title: tr('Checkup'),
          small: true,
          control: OutlinedButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CheckupScreen(only: [src.id]))),
              child: Text(tr('Check'))),
        ),
      ]);
}

/// An id for a site the user adds, from its address: `https://www.example.com` → `com.example`.
String siteIdFor(Uri u) {
  final labels = u.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '').split('.').reversed;
  return labels.map((l) => l.replaceAll(RegExp(r'[^a-z0-9-]'), '')).where((l) => l.isNotEmpty).join('.');
}

/// A site of the user's own on a theme: installed themes and those the repos list.
class AddSiteScreen extends StatefulWidget {
  const AddSiteScreen({super.key});
  @override
  State<AddSiteScreen> createState() => _AddSiteScreenState();
}

typedef _ThemeChoice = ({String id, String name, String version, List<Map<String, Object?>> fields, RepoTheme? listed, Repo? repo});

class _AddSiteScreenState extends State<AddSiteScreen> {
  Extensions get ext => app.extensions;
  List<_ThemeChoice>? choices;
  String? theme;
  final address = TextEditingController(), name = TextEditingController(), language = TextEditingController(text: 'en');
  final values = <String, Object?>{};
  bool busy = false;

  @override
  void initState() {
    super.initState();
    name.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    address.dispose();
    name.dispose();
    language.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final out = <String, _ThemeChoice>{
      for (final t in ext.themes.values) t.id: (id: t.id, name: t.name, version: t.version, fields: t.fields, listed: null, repo: null),
    };
    final repos = await Future.wait([
      for (final r in ext.repos) ext.preview(r.url).then<Repo?>((x) => x, onError: (Object _) => null),
    ]);
    for (final r in repos.nonNulls) {
      for (final t in r.themes) {
        out.putIfAbsent(t.id, () => (id: t.id, name: t.name, version: t.version, fields: t.fields, listed: t, repo: r));
      }
    }
    if (!mounted) return;
    setState(() {
      choices = out.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (choices!.length == 1) theme = choices!.single.id;
    });
  }

  Future<void> _add() async {
    final t = choices?.where((c) => c.id == theme).firstOrNull;
    if (t == null) return toast(context, tr('Pick a theme'));
    var raw = address.text.trim();
    if (!raw.contains('://')) raw = 'https://$raw';
    final u = Uri.tryParse(raw.replaceFirst(RegExp(r'/+$'), ''));
    if (u == null || !u.isScheme('https') || u.host.isEmpty || !u.host.contains('.')) {
      return toast(context, tr('The address must start with https://'));
    }
    final id = siteIdFor(u);
    final lang = language.text.trim().toLowerCase();
    setState(() => busy = true);
    try {
      if (t.listed != null && !ext.themes.containsKey(t.id)) await ext.installTheme(t.listed!, t.repo!);
      await ext.addSite(t.id, {
        'id': id,
        'name': name.text.trim().isEmpty ? u.host.replaceFirst(RegExp(r'^www\.'), '') : name.text.trim(),
        'site': u.toString(),
        'languages': [if (lang.isNotEmpty) lang],
        for (final f in t.fields) '${f['key']}': values.containsKey(f['key']) ? values[f['key']] : f['default'],
      });
      final src = app.sources[id];
      String? problem;
      try {
        if (src != null && (await src.search(SearchQuery())).items.isEmpty) problem = tr('Its list is empty');
      } catch (e) {
        problem = '$e';
      }
      if (!mounted) return;
      if (problem != null &&
          !await confirm(context, tr('Keep {name}?', {'name': ext.installed[id]?.manifest['name'] ?? id}),
              tr('It did not answer as a {theme} site: {error}', {'theme': t.name, 'error': problem}),
              ok: tr('Keep'))) {
        await ext.uninstall(id);
        return;
      }
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => ExtensionPage(id)));
    } on StateError catch (e) {
      if (mounted) toast(context, e.message);
    } on RepoException catch (e) {
      if (mounted) toast(context, e.message);
    } on ExtensionException catch (e) {
      if (mounted) toast(context, e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsLook(child: Builder(builder: _body));

  Widget _body(BuildContext context) {
    final list = choices;
    final t = list?.where((c) => c.id == theme).firstOrNull;
    Widget field(TextEditingController c, {String? hint, TextInputType? type}) => TextField(
          controller: c,
          keyboardType: type,
          decoration: InputDecoration(isDense: true, hintText: hint),
        );
    return Pane(
      title: tr('Add a site'),
      onBack: () => Navigator.of(context).maybePop(),
      body: list == null
          ? const Center(child: Spinner())
          : list.isEmpty
              ? EmptyState(Icons.web_asset_off_outlined, tr('No themes in your repos'))
              : _Readable(children: [
                  Section(title: tr('Theme'), children: [
                    for (final c in list)
                      FieldRow(
                        title: c.name,
                        help: [tr('Version {version}', {'version': c.version}), if (ext.themes.containsKey(c.id)) plural(ext.sitesOn(c.id), '1 site', '{n} sites')].join(' · '),
                        selected: c.id == theme,
                        small: true,
                        onTap: () => setState(() => theme = c.id),
                        control: SizedBox(width: 40, child: c.id == theme ? Icon(Icons.check, color: Palette(context).s.primary) : null),
                      ),
                  ]),
                  Section(title: tr('Site'), children: [
                    FieldRow(title: tr('Address'), wide: true, control: field(address, hint: 'https://example.com', type: TextInputType.url)),
                    FieldRow(title: tr('Name'), wide: true, control: field(name)),
                    FieldRow(title: tr('Language'), help: tr('A code like en or es'), wide: true, control: field(language)),
                    for (final f in t?.fields ?? const <Map<String, Object?>>[]) _themeField(f),
                  ]),
                  Section(children: [
                    FieldRow(
                      title: tr('Add {name}', {'name': name.text.trim().isEmpty ? tr('the site') : name.text.trim()}),
                      control: busy ? const Spinner(size: 22) : FilledButton(onPressed: _add, child: Text(tr('Add'))),
                    ),
                  ]),
                ]),
    );
  }

  Widget _themeField(Map<String, Object?> f) {
    final key = '${f['key']}', label = '${f['label'] ?? key}', help = '${f['help'] ?? ''}';
    final value = values.containsKey(key) ? values[key] : f['default'];
    switch (f['type']) {
      case 'toggle':
        return FieldRow(title: label, help: help, small: true, control: AppSwitch(value: value == true, onChanged: (v) => setState(() => values[key] = v)));
      case 'select':
        final opts = [for (final o in (f['options'] as List?) ?? const []) if (o is Map) o];
        final current = opts.where((o) => o['value'] == value).firstOrNull;
        return FieldRow(
          title: label,
          help: help,
          control: Builder(
            builder: (c) => OutlinedButton.icon(
              onPressed: () => showActions(c, [
                for (final o in opts) MenuAct('${o['label'] ?? o['value']}', () => setState(() => values[key] = o['value']), checked: o['value'] == value),
              ]),
              icon: const Icon(Icons.arrow_drop_down),
              iconAlignment: IconAlignment.end,
              label: Text('${current?['label'] ?? value ?? tr('Choose')}'),
            ),
          ),
        );
      default:
        final number = f['type'] == 'number';
        return FieldRow(
          title: label,
          help: help,
          wide: true,
          control: TextFormField(
            key: ValueKey('field.$key'),
            initialValue: value == null ? '' : '$value',
            keyboardType: number ? TextInputType.number : TextInputType.text,
            decoration: const InputDecoration(isDense: true),
            onChanged: (v) => values[key] = number ? num.tryParse(v.trim()) : v.trim(),
          ),
        );
    }
  }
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

/// Capped at a readable width.
class _Readable extends StatelessWidget {
  /// Widgets and [LazySection]s.
  final List<Object> children;
  const _Readable({required this.children});
  @override
  Widget build(BuildContext context) => SectionList(
      padding: withBarRoom(context, settingsPadding(context)), maxWidth: 900, parts: children);
}

/// "passed 2 h ago; the one before lasted about 1 day", so the user knows when to expect the next.
String? checkTimes(({int? passed, int? lasted}) c) {
  String span(Duration d) => d.inMinutes < 60
      ? tr('{n} min', {'n': d.inMinutes.clamp(1, 59)})
      : d.inHours < 48
          ? tr('{n} h', {'n': d.inHours})
          : plural(d.inDays, '1 day', '{n} days');
  final passed = c.passed == null ? null : DateTime.fromMillisecondsSinceEpoch(c.passed!);
  final ago = passed == null ? null : DateTime.now().difference(passed);
  final lasted = c.lasted == null ? null : tr('about {time}', {'time': span(Duration(milliseconds: c.lasted!))});
  if (ago == null) return lasted == null ? null : tr('the last pass lasted {time}', {'time': lasted});
  final when = ago.inMinutes < 1 ? tr('just now') : tr('{time} ago', {'time': span(ago)});
  return lasted == null ? tr('passed {when}', {'when': when}) : tr('passed {when}; the one before lasted {time}', {'when': when, 'time': lasted});
}
