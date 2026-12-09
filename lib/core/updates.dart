import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'changelog.dart';
import 'update_manifest.dart';
import 'net.dart';
import 'settings.dart';
import 'win_spawn.dart';
import 'l10n.dart';

export 'update_manifest.dart';

/// Self-update for builds from tool/build_release.sh. update.json lists each file's size and
/// SHA-256 and is signed with our Ed25519 key, so update.url can be any mirror. Android also
/// checks the APK signature; on Linux this is the only check.

/// Only tool/build_release.sh sets this. Source builds and distro packages are updated by
/// whoever built them.
const updatesBuilt = bool.fromEnvironment('HON_UPDATES');

/// Extra trusted key for CI test builds only. Release builds never set it, and the Updates
/// screen shows when it's there.
const _testKey = String.fromEnvironment('HON_UPDATE_TEST_KEY');
const isTestBuild = _testKey != '';

List<String> get updateKeys => [...trustedUpdateKeys, if (isTestBuild) _testKey];

abstract class UpdateTarget {
  String? get asset;

  /// Shown to the user, or null.
  Future<String?> blocked();

  /// Clears leftovers of earlier updates. Returns a version already prepared and waiting.
  Future<String?> tidy(String current);

  Future<File> downloadFile();

  Future<void> prepare(File file, UpdateManifest m);

  Future<bool> silent();

  /// Android: false until the user allows installing apps.
  Future<bool> permitted() async => true;

  /// Linux only schedules the swap for when the app closes; elsewhere it installs now and the
  /// system closes the app.
  bool get onClose;

  Future<bool> metered() async => false;

  /// Null when underway, otherwise what stopped it.
  Future<String?> install({required bool restart});

  /// Android: the system installer reports later.
  void listen(void Function(String status, String message) onResult) {}
}

enum UpdatePhase { idle, checking, upToDate, available, downloading, ready, installing }

class Updater extends ChangeNotifier {
  final Net net;
  final Settings settings;
  final UpdateTarget? target;
  final List<String> keys;
  final DateTime Function() now;
  final Future<void> Function() beforeExit;
  Updater(this.net, this.settings, this.target,
      {List<String>? keys, DateTime Function()? now, Future<void> Function()? beforeExit})
      : keys = keys ?? updateKeys,
        now = now ?? DateTime.now,
        beforeExit = beforeExit ?? (() async {});

  /// A test install beside the real Hon (tool/test_apk.sh) never updates: an update would
  /// install the real Hon over the owner's.
  static const testApp = bool.fromEnvironment('HON_TEST_APP');

  bool get supported => target != null && !testApp;

  /// Empty until [start]; nothing is checked before then, since focus events come first and
  /// any version beats an unknown one.
  String current = '';
  UpdatePhase phase = UpdatePhase.idle;
  UpdateManifest? offer;
  int done = 0, total = 0;

  /// Last failure, until the next try. [errorShown]: the user asked, rather than a background check.
  String error = '';
  bool errorShown = false;

  String? blockedReason;

  bool waitingForWifi = false;

  bool needsUser = false;

  bool needsPermission = false;

  /// Linux: the swap helper is waiting for the app to exit.
  bool scheduled = false;

  Future<String?>? _tidied;
  Timer? _timer;
  bool _checkedThisRun = false;

  DateTime? get lastChecked => DateTime.tryParse('${settings.raw('update.checked') ?? ''}');
  String get mode => settings.s('update.mode');
  /// A URL, or a folder (path or file: URI) holding a release.
  Uri get base {
    final u = settings.s('update.url').trim();
    if (!u.contains('://')) return Uri.directory(u);
    return Uri.parse(u.endsWith('/') ? u : '$u/');
  }

  Future<List<int>> _small(Uri u, int max) async {
    if (u.scheme != 'file') return net.fetchSmall(u, maxBytes: max);
    final f = File.fromUri(u);
    try {
      if (await f.length() > max) throw UpdateException(tr('{path} is too large', {'path': f.path}));
      return await f.readAsBytes();
    } on FileSystemException catch (e) {
      throw UpdateException(tr("Couldn't read {path} ({error})", {'path': f.path, 'error': e.osError?.message ?? e.message}));
    }
  }

  /// Worth a badge and a notice.
  bool get wantsAttention =>
      supported &&
      offer != null &&
      settings.raw('update.skip') != offer!.version &&
      ((phase == UpdatePhase.available && (mode == 'notify' || blockedReason != null)) || (phase == UpdatePhase.ready && !scheduled && (needsUser || mode == 'ask')));

  void _set(void Function() f) {
    f();
    notifyListeners();
  }

  /// After the first frame: tidy up, then check if one is due.
  Future<void> start(String version) async {
    current = version;
    if (!supported) return;
    target!.listen(installResult);
    blockedReason = await target!.blocked();
    final waiting = await (_tidied ??= target!.tidy(current));
    if (waiting != null && blockedReason == null) {
      // Prepared earlier but the helper never ran (a reboot, say).
      _set(() {
        offer = UpdateManifest(waiting, null, const [], const {});
        phase = UpdatePhase.ready;
      });
      await _afterReady();
    }
    notifyListeners();
    _timer = Timer.periodic(const Duration(hours: 1), (_) => _checkIfDue());
    await _checkIfDue();
  }

  bool get _due {
    if (mode == 'off') return false;
    final every = int.tryParse(settings.s('update.every')) ?? 24;
    if (every == 0) return !_checkedThisRun;
    final last = lastChecked;
    return last == null || now().difference(last) >= Duration(hours: every) || last.isAfter(now());
  }

  Future<void> _checkIfDue() async {
    if (_due) await check();
  }

  Future<void> resumed() async {
    if (!supported || current.isEmpty) return;
    if (needsPermission && await target!.permitted()) {
      // Just allowed from our prompt: carry on.
      _set(() => needsPermission = false);
      await install();
      return;
    }
    await _checkIfDue();
    if (phase == UpdatePhase.available && waitingForWifi) await download();
  }

  /// Android: going to the background is a good moment for an automatic install, which closes
  /// the app.
  Future<void> hidden() async {
    if (!supported || current.isEmpty || phase != UpdatePhase.ready || mode != 'auto' || needsUser || target!.onClose) return;
    if (await target!.silent()) await install();
  }

  /// [manual] reports failures and offers a skipped version again.
  Future<void> check({bool manual = false}) async {
    if (!supported || current.isEmpty || const {UpdatePhase.checking, UpdatePhase.downloading, UpdatePhase.installing}.contains(phase)) {
      return;
    }
    if (phase == UpdatePhase.ready && !manual) return;
    await (_tidied ??= target!.tidy(current));
    final before = phase;
    _set(() {
      phase = UpdatePhase.checking;
      error = '';
    });
    try {
      final json = await _small(base.resolve('update.json'), 256 << 10);
      final sig = utf8.decode(await _small(base.resolve('update.json.sig'), 4 << 10), allowMalformed: true);
      final m = UpdateManifest.verify(json, sig, keys);
      _checkedThisRun = true;
      settings.set('update.checked', now().toIso8601String());
      if (before == UpdatePhase.ready && offer != null && compareVersions(m.version, offer!.version) <= 0) {
        _set(() => phase = UpdatePhase.ready);
        return;
      }
      if (compareVersions(m.version, current) <= 0) {
        _set(() {
          phase = UpdatePhase.upToDate;
          offer = null;
        });
        return;
      }
      if (manual && settings.raw('update.skip') == m.version) settings.set('update.skip', null);
      _set(() {
        offer = m;
        phase = UpdatePhase.available;
      });
      final skipped = settings.raw('update.skip') == m.version;
      if ((mode == 'auto' || mode == 'ask') && !skipped) await download();
    } on Exception catch (e) {
      _set(() {
        phase = before == UpdatePhase.ready ? before : UpdatePhase.idle;
        error = e is NetException ? tr("Couldn't reach the update address ({error})", {'error': e.message}) : '$e';
        errorShown = manual;
      });
    }
  }

  Future<void> download({bool manual = false}) async {
    final m = offer, t = target;
    if (m == null || t == null || phase == UpdatePhase.downloading) return;
    final file = m.files[t.asset];
    if (file == null || blockedReason != null) return;
    if (!manual && !settings.b('update.metered') && await t.metered()) {
      _set(() => waitingForWifi = true);
      return;
    }
    _set(() {
      phase = UpdatePhase.downloading;
      waitingForWifi = false;
      error = '';
      done = 0;
      total = file.size;
    });
    final into = await t.downloadFile();
    try {
      var shown = -1;
      final from = base.resolve(file.name);
      if (from.scheme == 'file') {
        try {
          await File.fromUri(from).copy(into.path);
        } on FileSystemException catch (e) {
          throw UpdateException(tr("Couldn't read {path} ({error})", {'path': from.toFilePath(), 'error': e.osError?.message ?? e.message}));
        }
      } else {
        await net.download(from, into, maxBytes: file.size, progress: (d, _) {
          done = d;
          final pct = d * 100 ~/ (file.size == 0 ? 1 : file.size);
          if (pct != shown) {
            shown = pct; // once per percent
            notifyListeners();
          }
        });
      }
      final got = await sha256.bind(into.openRead()).first;
      if (await into.length() != file.size || '$got' != file.sha256) {
        throw UpdateException(tr('The download does not match the signed description, so it was not used'));
      }
      await t.prepare(into, m);
      _set(() => phase = UpdatePhase.ready);
      await _afterReady();
    } on Exception catch (e) {
      if (await into.exists()) await into.delete().catchError((_) => into);
      _set(() {
        phase = UpdatePhase.available;
        error = e is NetException ? tr('The download failed ({error})', {'error': e.message}) : '$e';
        errorShown = true;
      });
    }
  }

  Future<void> _afterReady() async {
    if (mode != 'auto' || needsUser) return;
    if (target!.onClose) {
      // The swap waits for the app to close, so set it up now.
      await install(restart: false);
      // For CI to press "Restart now" in test builds.
      if (isTestBuild && scheduled && Platform.environment['HON_TEST_RESTART'] == '1') await install();
    } else if (!await target!.silent()) {
      _set(() => needsUser = true); // Android will ask; let the user start it
    }
  }

  /// Linux: swapped in once Hon closes, or now with [restart]. Android: the system installer
  /// takes over.
  Future<void> install({bool restart = true}) async {
    final t = target;
    if (t == null || phase != UpdatePhase.ready) return;
    String? problem;
    try {
      if (restart) await beforeExit();
      problem = await t.install(restart: restart);
    } on Object catch (e) {
      problem = '$e';
    }
    if (problem == 'permission') {
      _set(() {
        needsPermission = true;
        needsUser = true;
      });
    } else if (problem case final String message) {
      _set(() {
        error = message;
        errorShown = true;
        needsUser = true;
      });
    } else {
      _set(() {
        error = '';
        if (t.onClose) {
          scheduled = true;
        } else {
          phase = UpdatePhase.installing;
        }
      });
    }
  }

  /// The app is closed on success.
  void installResult(String status, String message) => _set(() {
        phase = UpdatePhase.ready;
        needsUser = true;
        if (status == 'failed') {
          error = message.isEmpty ? tr('Android did not install the update') : tr('Android did not install the update: {error}', {'error': message});
          errorShown = true;
        }
      });

  void skip() {
    final v = offer?.version;
    if (v == null) return;
    settings.set('update.skip', v);
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}


/// Swaps the release folder once nothing runs from it, then starts the new version if asked.
/// Run detached by /bin/sh with: bundle staged previous restart-marker lock executable-name.
/// The old folder stays as `previous` so a bad version can be undone by hand. One helper per
/// folder (flock, where available).
@visibleForTesting
const linuxSwapScript = r'''
bundle=$1 staged=$2 previous=$3 marker=$4 lock=$5 exe=$1/$6
if command -v flock >/dev/null 2>&1; then
  exec 9>"$lock" || exit 1
  flock -n 9 || exit 0
fi
waited=0
while :; do
  busy=
  for d in /proc/[0-9]*; do
    [ "$(readlink "$d/exe" 2>/dev/null)" = "$exe" ] && { busy=1; break; }
  done
  [ -z "$busy" ] && break
  waited=$((waited + 1))
  [ "$waited" -gt 172800 ] && exit 1
  sleep 1
done
[ -d "$staged" ] || exit 0
rm -rf "$previous"
mv "$bundle" "$previous" || exit 1
if ! mv "$staged" "$bundle"; then
  mv "$previous" "$bundle"
  exit 1
fi
if [ -f "$marker" ]; then
  rm -f "$marker"
  # The new copy must not inherit the lock: a later helper needs it.
  exec 9>&-
  cd "$bundle" && exec "$exe"
fi
''';

/// The Linux tarball and the Windows zip: the folder is replaced whole once nothing runs from
/// it, the old one kept as [previous].
abstract class FolderTarget extends UpdateTarget {
  final String exe;

  /// Folders that must not be inside the release folder (library, settings, cache) or an update
  /// would replace them.
  final List<String> Function() keep;

  FolderTarget(this.exe, {required this.keep});

  String get bundle => p.dirname(exe);
  String get _parent => p.dirname(bundle);
  String side(String what) => p.join(_parent, '.${p.basename(bundle)}.$what');
  String get staged => side('update');
  String get previous => side('previous');
  String get marker => side('restart');

  /// Moved into the new version by the helper (portable Windows data), so [keep] may point into it.
  String? get carried => null;

  Future<void> unpack(File file, Directory into);

  /// Throws unless [root] is a complete build.
  Future<void> check(String root);

  Future<void> startHelper();

  @override
  Future<String?> blocked() async {
    if (!await Directory(p.join(bundle, 'data', 'flutter_assets')).exists()) {
      return tr('Hon is not running from a release folder');
    }
    final c = carried;
    for (final d in keep()) {
      if (d.isEmpty) continue;
      final full = p.normalize(p.absolute(d));
      if (c != null && (p.equals(full, c) || p.isWithin(c, full))) continue;
      if (p.equals(full, bundle) || p.isWithin(bundle, full)) {
        return tr("{path} is inside Hon's own folder, and an update replaces that folder. Move it elsewhere first", {'path': d});
      }
    }
    for (final d in [_parent, bundle]) {
      final probe = File(p.join(d, '.hon-write-test'));
      try {
        await probe.writeAsString('');
        await probe.delete();
      } on FileSystemException {
        return tr("Hon can't write to {path}, so it can't replace itself", {'path': d});
      }
    }
    return null;
  }

  @override
  Future<String?> tidy(String current) async {
    for (final s in ['download', 'unpack']) {
      for (final e in [File(side(s)), File('${side(s)}.part'), Directory(side(s))]) {
        try {
          if (await e.exists()) await e.delete(recursive: true);
        } on FileSystemException {
          continue;
        }
      }
    }
    final v = await _version(staged);
    if (v != null && compareVersions(v, current) > 0) return v;
    try {
      if (await Directory(staged).exists()) await Directory(staged).delete(recursive: true);
      if (await File(marker).exists()) await File(marker).delete();
    } on FileSystemException {
      return null;
    }
    return null;
  }

  static Future<String?> _version(String folder) async {
    try {
      return pubspecVersion(await File(p.join(folder, 'data', 'flutter_assets', 'pubspec.yaml')).readAsString());
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<File> downloadFile() async => File(side('download'));

  @override
  Future<void> prepare(File file, UpdateManifest m) async {
    final work = Directory(side('unpack'));
    if (await work.exists()) await work.delete(recursive: true);
    await work.create(recursive: true);
    try {
      await unpack(file, work);
      final top = await work.list().toList();
      if (top.length != 1 || top.single is! Directory) throw UpdateException(tr('The update is not laid out as expected'));
      final root = top.single.path;
      await check(root);
      final v = await _version(root);
      if (v != m.version) throw UpdateException(tr('The update says it is {found}, not {version}', {'found': v ?? tr('no version'), 'version': m.version}));
      if (await Directory(staged).exists()) await Directory(staged).delete(recursive: true);
      await Directory(root).rename(staged);
    } finally {
      if (await work.exists()) await work.delete(recursive: true);
      if (await file.exists()) await file.delete();
    }
  }

  @override
  Future<bool> silent() async => true;

  @override
  bool get onClose => true;

  bool _spawned = false;

  @override
  Future<String?> install({required bool restart}) async {
    if (!await Directory(staged).exists()) return tr('The prepared update is gone; check again');
    if (restart) await File(marker).writeAsString('');
    if (!_spawned) {
      try {
        await startHelper();
      } on Exception catch (e) {
        return tr("Couldn't start the installer ({error})", {'error': e});
      }
      _spawned = true;
    }
    if (restart) exit(0);
    return null;
  }
}

class LinuxTarget extends FolderTarget {
  /// Replaced in tests.
  final Future<void> Function(List<String> args) spawn;

  LinuxTarget(super.exe, {required super.keep, Future<void> Function(List<String>)? spawn}) : spawn = spawn ?? _spawn;

  static Future<void> _spawn(List<String> args) async {
    await Process.start('/bin/sh', ['-c', linuxSwapScript, 'hon-update', ...args], mode: ProcessStartMode.detached);
  }

  @override
  String? get asset => ReleaseFiles.linuxTar;

  @override
  Future<void> unpack(File file, Directory into) async {
    final r = await Process.run('tar', ['-xzf', file.path, '-C', into.path, '--no-same-owner']);
    if (r.exitCode != 0) throw UpdateException(tr('The update could not be unpacked: {error}', {'error': r.stderr}).trim());
  }

  @override
  Future<void> check(String root) async {
    // The helper starts the program by name, so it keeps its name across versions.
    final program = File(p.join(root, p.basename(exe)));
    if (!await program.exists() || (await program.stat()).mode & 0x40 == 0) {
      throw UpdateException(tr('The update has no {name} program', {'name': p.basename(exe)}));
    }
    if (!await Directory(p.join(root, 'lib')).exists()) throw UpdateException(tr('The update is missing its libraries'));
  }

  @override
  Future<void> startHelper() => spawn([bundle, staged, previous, marker, side('lock'), p.basename(exe)]);
}

/// Renaming a new AppImage over the running one is safe (the old file stays open), so the
/// update is in place at once and starts next launch.
class AppImageTarget extends UpdateTarget {
  /// From `$APPIMAGE`.
  final String image;
  final Future<void> Function(String image) launch;

  AppImageTarget(this.image, {Future<void> Function(String)? launch}) : launch = launch ?? _launch;

  static Future<void> _launch(String image) async {
    await Process.start(image, const [], mode: ProcessStartMode.detached);
  }

  String side(String what) => p.join(p.dirname(image), '.${p.basename(image)}.$what');
  String get staged => side('update');
  String get previous => side('previous');

  @override
  String? get asset => ReleaseFiles.appImage;

  @override
  Future<String?> blocked() async {
    final dir = p.dirname(image);
    final probe = File(p.join(dir, '.hon-write-test'));
    try {
      await probe.writeAsString('');
      await probe.delete();
    } on FileSystemException {
      return tr("Hon can't write to {path}, so it can't replace itself", {'path': dir});
    }
    return null;
  }

  @override
  Future<String?> tidy(String current) async {
    for (final f in [side('download'), '${side('download')}.part', staged]) {
      try {
        if (await File(f).exists()) await File(f).delete();
      } on FileSystemException {
        continue;
      }
    }
    return null;
  }

  @override
  Future<File> downloadFile() async => File(side('download'));

  @override
  Future<void> prepare(File file, UpdateManifest m) async {
    final head = await file.openRead(0, 11).expand((b) => b).toList();
    // ELF, then the AppImage type 2 magic at offset 8.
    if (head.length < 11 || head[0] != 0x7f || head[1] != 0x45 || head[8] != 0x41 || head[9] != 0x49 || head[10] != 2) {
      await file.delete();
      throw UpdateException(tr('The download is not an AppImage'));
    }
    await Process.run('chmod', ['755', file.path]);
    await file.rename(staged);
  }

  @override
  Future<bool> silent() async => true;

  @override
  bool get onClose => true;

  @override
  Future<String?> install({required bool restart}) async {
    if (!await File(staged).exists()) {
      if (!restart) return tr('The prepared update is gone; check again');
    } else {
      try {
        if (await File(previous).exists()) await File(previous).delete();
        await File(image).rename(previous);
        try {
          await File(staged).rename(image);
        } on FileSystemException {
          await File(previous).rename(image);
          rethrow;
        }
      } on FileSystemException catch (e) {
        return tr("Couldn't replace {name} ({error})", {'name': p.basename(image), 'error': e.message});
      }
    }
    if (restart) {
      await launch(image);
      exit(0);
    }
    return null;
  }
}

/// Folder swap or installer run once Hon has exited. Run detached by powershell.exe -File with:
/// mode (swap|setup), program, staged folder or installer, previous, restart marker, carried
/// folder, lock name. Unused ones are `none`: PowerShell drops empty arguments and reads a
/// lone `-` as a parameter name.
@visibleForTesting
const windowsHelperScript = r"""
param([string]$Mode, [string]$Exe, [string]$Staged, [string]$Previous, [string]$Marker, [string]$Carry, [string]$Lock)
$ErrorActionPreference = 'Stop'
try { Start-Transcript -LiteralPath "$PSCommandPath.log" | Out-Null } catch { }
$lockHandle = New-Object System.Threading.Mutex($false, "Local\$Lock")
if (-not $lockHandle.WaitOne(0)) { exit 0 }
$bundle = Split-Path -Parent $Exe
$name = [IO.Path]::GetFileNameWithoutExtension($Exe)
# Reading another process's path can throw (access denied), hence try.
function Running {
  foreach ($p in [Diagnostics.Process]::GetProcessesByName($name)) {
    try { if ($p.MainModule.FileName -eq $Exe) { return $true } } catch { }
  }
  return $false
}
$deadline = (Get-Date).AddHours(48)
while (Running) {
  if ((Get-Date) -gt $deadline) { exit 1 }
  Start-Sleep -Seconds 1
}
# Antivirus scans and Explorer windows hold files for a moment after exit.
function Retry([scriptblock]$Step) {
  for ($i = 0; $i -lt 60; $i++) {
    try { & $Step; return $true } catch { Start-Sleep -Seconds 1 }
  }
  return $false
}
if (-not (Test-Path -LiteralPath $Staged)) { exit 0 }
if ($Mode -eq 'setup') {
  # Start-Process -Wait -PassThru can report no exit code; this can't.
  $start = New-Object Diagnostics.ProcessStartInfo($Staged, '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-')
  $start.UseShellExecute = $false
  $setup = [Diagnostics.Process]::Start($start)
  $setup.WaitForExit()
  $code = $setup.ExitCode
  "installer exit code: $code"
  Remove-Item -LiteralPath $Staged -Force -ErrorAction SilentlyContinue
  if ($code -ne 0) { exit 1 }
} else {
  $moved = $false
  if ($Carry -and (Test-Path -LiteralPath (Join-Path $bundle $Carry))) {
    $into = Join-Path $Staged $Carry
    if (Test-Path -LiteralPath $into) { Remove-Item -LiteralPath $into -Recurse -Force }
    if (-not (Retry { Move-Item -LiteralPath (Join-Path $bundle $Carry) -Destination $into })) { exit 1 }
    $moved = $true
  }
  if (Test-Path -LiteralPath $Previous) { Remove-Item -LiteralPath $Previous -Recurse -Force }
  if (-not (Retry { Rename-Item -LiteralPath $bundle -NewName (Split-Path -Leaf $Previous) })) {
    if ($moved) { Move-Item -LiteralPath (Join-Path $Staged $Carry) -Destination (Join-Path $bundle $Carry) }
    exit 1
  }
  if (-not (Retry { Rename-Item -LiteralPath $Staged -NewName (Split-Path -Leaf $bundle) })) {
    Rename-Item -LiteralPath $Previous -NewName (Split-Path -Leaf $bundle)
    if ($moved) { Move-Item -LiteralPath (Join-Path $Staged $Carry) -Destination (Join-Path $bundle $Carry) }
    exit 1
  }
  attrib +h "$Previous"
}
if (Test-Path -LiteralPath $Marker) {
  Remove-Item -LiteralPath $Marker -Force
  $lockHandle.ReleaseMutex()
  Start-Process -FilePath $Exe -WorkingDirectory $bundle
}
""";

Future<void> _startWindowsHelper(String scriptFile, List<String> args) async {
  final log = File('$scriptFile.log');
  if (await log.exists()) await log.delete();
  await File(scriptFile).writeAsString(windowsHelperScript);
  final ps = p.join(Platform.environment['SystemRoot'] ?? r'C:\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  spawnHidden(ps, ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', scriptFile, ...args],
      workingDirectory: p.dirname(scriptFile));
  // Its first act is opening this log, so no log means it never started.
  for (var i = 0; i < 100 && !await log.exists(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  if (!await log.exists()) throw UpdateException("The update helper didn't start (no $scriptFile.log)");
}

String _lockName(String path) => 'HonUpdate-${sha256.convert(utf8.encode(path.toLowerCase())).toString().substring(0, 16)}';

const portableData = 'userdata';

/// Settings and library live in [portableData] next to the program, so they move into each
/// new version.
class WindowsZipTarget extends FolderTarget {
  final Future<void> Function(String script, List<String> args) spawn;

  WindowsZipTarget(super.exe, {required super.keep, Future<void> Function(String, List<String>)? spawn})
      : spawn = spawn ?? _startWindowsHelper;

  @override
  String? get asset => ReleaseFiles.windowsZip;

  @override
  String get carried => p.join(bundle, portableData);

  @override
  Future<void> unpack(File file, Directory into) async {
    final input = InputFileStream(file.path);
    try {
      for (final f in ZipDecoder().decodeStream(input).files) {
        final out = p.normalize(p.join(into.path, f.name));
        if (!p.isWithin(into.path, out)) throw UpdateException(tr('The update has a file outside its folder'));
        if (f.isFile) {
          await Directory(p.dirname(out)).create(recursive: true);
          await File(out).writeAsBytes(f.content);
        } else {
          await Directory(out).create(recursive: true);
        }
      }
    } on FormatException catch (e) {
      throw UpdateException(tr('The update could not be unpacked ({error})', {'error': e}));
    } finally {
      input.closeSync();
    }
  }

  @override
  Future<void> check(String root) async {
    for (final f in [p.basename(exe), 'flutter_windows.dll']) {
      if (!await File(p.join(root, f)).exists()) throw UpdateException(tr('The update has no {name}', {'name': f}));
    }
  }

  @override
  Future<void> startHelper() =>
      spawn(side('update.ps1'), ['swap', exe, staged, previous, marker, portableData, _lockName(bundle)]);
}

/// Runs the new installer silently after exit, which keeps the uninstaller and Start menu
/// entry right.
class WindowsSetupTarget extends UpdateTarget {
  final String exe, cacheDir;
  final Future<void> Function(String script, List<String> args) spawn;

  WindowsSetupTarget(this.exe, this.cacheDir, {Future<void> Function(String, List<String>)? spawn})
      : spawn = spawn ?? _startWindowsHelper;

  Directory get _dir => Directory(p.join(cacheDir, 'updates'));
  String _setup(String version) => p.join(_dir.path, 'hon-setup-$version.exe');
  String get marker => p.join(_dir.path, 'restart');
  String? _staged;

  @override
  String? get asset => ReleaseFiles.windowsSetup;

  @override
  Future<String?> blocked() async => null;

  @override
  Future<String?> tidy(String current) async {
    if (!await _dir.exists()) return null;
    final files = await _dir.list().toList();
    String? best;
    for (final e in files) {
      final v = RegExp(r'hon-setup-(.+)\.exe$').firstMatch(p.basename(e.path))?.group(1);
      if (v != null && isVersion(v) && compareVersions(v, current) > 0 && (best == null || compareVersions(v, best) > 0)) best = v;
    }
    _staged = best == null ? null : _setup(best);
    for (final e in files) {
      if (e.path == _staged || const {'.ps1', '.log'}.contains(p.extension(e.path))) continue;
      try {
        await e.delete(recursive: true);
      } on FileSystemException {
        continue;
      }
    }
    return best;
  }

  @override
  Future<File> downloadFile() async {
    await _dir.create(recursive: true);
    return File(p.join(_dir.path, 'download'));
  }

  @override
  Future<void> prepare(File file, UpdateManifest m) async {
    final head = await file.openRead(0, 2).expand((b) => b).toList();
    if (head.length < 2 || head[0] != 0x4d || head[1] != 0x5a) {
      await file.delete();
      throw UpdateException(tr('The download is not a Windows installer'));
    }
    _staged = _setup(m.version);
    await file.rename(_staged!);
  }

  @override
  Future<bool> silent() async => true;

  @override
  bool get onClose => true;

  bool _spawned = false;

  @override
  Future<String?> install({required bool restart}) async {
    final setup = _staged;
    if (setup == null || !await File(setup).exists()) return tr('The prepared update is gone; check again');
    if (restart) await File(marker).writeAsString('');
    if (!_spawned) {
      try {
        await spawn(p.join(_dir.path, 'update.ps1'), ['setup', exe, setup, 'none', marker, 'none', _lockName(p.dirname(exe))]);
      } on Exception catch (e) {
        return tr("Couldn't start the installer ({error})", {'error': e});
      }
      _spawned = true;
    }
    if (restart) exit(0);
    return null;
  }
}

/// iOS only lets whatever sideloaded an IPA replace it, so updates are only announced.
class IosTarget extends UpdateTarget {
  @override
  String? get asset => ReleaseFiles.ios;

  @override
  Future<String?> blocked() async => tr("iOS doesn't let sideloaded apps replace themselves");

  @override
  Future<String?> tidy(String current) async => null;

  @override
  Future<File> downloadFile() => throw UnsupportedError('iOS');

  @override
  Future<void> prepare(File file, UpdateManifest m) => throw UnsupportedError('iOS');

  @override
  Future<bool> silent() async => false;

  @override
  bool get onClose => false;

  @override
  Future<String?> install({required bool restart}) async => tr("iOS doesn't let sideloaded apps replace themselves");
}

/// PackageInstaller (`MainActivity.kt`). From Android 12, once the user allowed Hon to install
/// apps, its own updates can go through without a prompt.
class AndroidTarget extends UpdateTarget {
  static const channel = MethodChannel('hon/update');
  final String cacheDir;
  AndroidTarget(this.cacheDir);

  Directory get _dir => Directory(p.join(cacheDir, 'updates'));

  @override
  String? get asset => ReleaseFiles.android();

  @override
  Future<String?> blocked() async => asset == null ? tr("There is no build for this phone's processor") : null;

  @override
  Future<String?> tidy(String current) async {
    // The APK is deleted once installed; a newer one is downloaded again.
    try {
      if (await _dir.exists()) await _dir.delete(recursive: true);
    } on FileSystemException {
      return null;
    }
    return null;
  }

  @override
  Future<File> downloadFile() async => File(p.join(_dir.path, asset ?? 'update.apk'));

  @override
  Future<void> prepare(File file, UpdateManifest m) async {
    final info = await channel.invokeMapMethod<String, Object?>('checkApk', file.path);
    if (info == null || info['ours'] != true) throw UpdateException(tr('The download is not a Hon update'));
    if (info['version'] != m.version) throw UpdateException(tr('The update says it is {found}, not {version}', {'found': info['version'], 'version': m.version}));
  }

  @override
  Future<bool> silent() async => await channel.invokeMethod<bool>('canInstallSilently') ?? false;

  @override
  Future<bool> permitted() async => await channel.invokeMethod<bool>('permitted') ?? false;

  @override
  Future<bool> metered() async => await channel.invokeMethod<bool>('metered') ?? false;

  @override
  bool get onClose => false;

  @override
  Future<String?> install({required bool restart}) async {
    final f = await downloadFile();
    if (!await f.exists()) return tr('The downloaded update is gone; check again');
    final r = await channel.invokeMethod<String>('install', f.path);
    return r == 'committed' ? null : (r ?? 'failed');
  }

  @override
  void listen(void Function(String status, String message) onResult) => channel.setMethodCallHandler((call) async {
        if (call.method == 'installResult') {
          final a = (call.arguments as Map).cast<String, Object?>();
          onResult('${a['status']}', '${a['message'] ?? ''}');
        }
      });

  static Future<void> openPermission() => channel.invokeMethod('openPermission');
}
