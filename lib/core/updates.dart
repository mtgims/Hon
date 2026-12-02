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

export 'update_manifest.dart';

/// Self-update for builds made by tool/build_release.sh. update.json lists each
/// file's size and SHA-256 and is signed with the developers' Ed25519 key, so
/// update.url can point at any mirror: nothing unsigned gets installed. (Android
/// checks the APK signature too; for Linux this is the only check.)

/// Only tool/build_release.sh sets this. Builds from source or distro packages
/// are updated by whoever built them.
const updatesBuilt = bool.fromEnvironment('HON_UPDATES');

/// An extra trusted key, only in test builds (the CI's test-builds branch).
/// tool/build_release.sh never sets it, and the Updates screen shows it.
const _testKey = String.fromEnvironment('HON_UPDATE_TEST_KEY');
const isTestBuild = _testKey != '';

List<String> get updateKeys => [...trustedUpdateKeys, if (isTestBuild) _testKey];

/// How one platform puts a downloaded version in place.
abstract class UpdateTarget {
  String? get asset;

  /// Why this copy can't replace itself (shown to the user), or null.
  Future<String?> blocked();

  /// Leftovers of earlier updates go; returns the version already prepared
  /// and waiting to be installed, if any.
  Future<String?> tidy(String current);

  Future<File> downloadFile();

  Future<void> prepare(File file, UpdateManifest m);

  /// True when [install] needs no confirmation from the user.
  Future<bool> silent();

  /// False while the system still has to allow installing (Android).
  Future<bool> permitted() async => true;

  /// True when [install] only schedules the swap for when the app closes
  /// (Linux); false when it installs now and the system closes the app.
  bool get onClose;

  Future<bool> metered() async => false;

  /// Starts installing. Returns null when underway, or what stops it.
  Future<String?> install({required bool restart});

  /// Reports from the system installer that arrive later (Android).
  void listen(void Function(String status, String message) onResult) {}
}

enum UpdatePhase { idle, checking, upToDate, available, downloading, ready, installing }

/// Looks for new versions, downloads and installs them, as `update.*` says.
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

  /// False for builds that don't update themselves (see [updatesBuilt]).
  bool get supported => target != null;

  /// The running version; empty until [start]. Nothing is checked before
  /// then: focus events arrive first, and any version beats an unknown one.
  String current = '';
  UpdatePhase phase = UpdatePhase.idle;
  UpdateManifest? offer;
  int done = 0, total = 0;

  /// Last failure, kept until the next attempt. [errorShown] tells whether
  /// the user asked (and should be told) or it was a background check.
  String error = '';
  bool errorShown = false;

  String? blockedReason;

  bool waitingForWifi = false;

  bool needsUser = false;

  bool needsPermission = false;

  /// Linux: the swap helper is running and waits for the app to exit.
  bool scheduled = false;

  Future<String?>? _tidied;
  Timer? _timer;
  bool _checkedThisRun = false;

  DateTime? get lastChecked => DateTime.tryParse('${settings.raw('update.checked') ?? ''}');
  String get mode => settings.s('update.mode');
  /// A web address, or a folder (path or file: URI) holding a release's files.
  Uri get base {
    final u = settings.s('update.url').trim();
    if (!u.contains('://')) return Uri.directory(u);
    return Uri.parse(u.endsWith('/') ? u : '$u/');
  }

  Future<List<int>> _small(Uri u, int max) async {
    if (u.scheme != 'file') return net.fetchSmall(u, maxBytes: max);
    final f = File.fromUri(u);
    try {
      if (await f.length() > max) throw UpdateException('${f.path} is too large');
      return await f.readAsBytes();
    } on FileSystemException catch (e) {
      throw UpdateException("Couldn't read ${f.path} (${e.osError?.message ?? e.message})");
    }
  }

  /// Something the user has to act on: worth a badge and a notice.
  bool get wantsAttention =>
      supported &&
      offer != null &&
      settings.raw('update.skip') != offer!.version &&
      ((phase == UpdatePhase.available && (mode == 'notify' || blockedReason != null)) || (phase == UpdatePhase.ready && !scheduled && (needsUser || mode == 'ask')));

  void _set(void Function() f) {
    f();
    notifyListeners();
  }

  /// Once, after the first frame: tidies, then checks when one is due.
  Future<void> start(String version) async {
    current = version;
    if (!supported) return;
    target!.listen(installResult);
    blockedReason = await target!.blocked();
    final waiting = await (_tidied ??= target!.tidy(current));
    if (waiting != null && blockedReason == null) {
      // Prepared earlier (the helper did not run, say after a reboot).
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
      // Just allowed from our prompt: carry on with what was asked.
      _set(() => needsPermission = false);
      await install();
      return;
    }
    await _checkIfDue();
    if (phase == UpdatePhase.available && waitingForWifi) await download();
  }

  /// Android: the app went to the background, a good moment for an
  /// automatic install, which closes the app.
  Future<void> hidden() async {
    if (!supported || current.isEmpty || phase != UpdatePhase.ready || mode != 'auto' || needsUser || target!.onClose) return;
    if (await target!.silent()) await install();
  }

  /// Asks the update address for the newest version. [manual]: the user
  /// asked, so failures are reported and a skipped version is offered again.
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
        error = e is NetException ? "Couldn't reach the update address (${e.message})" : '$e';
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
          throw UpdateException("Couldn't read ${from.toFilePath()} (${e.osError?.message ?? e.message})");
        }
      } else {
        await net.download(from, into, maxBytes: file.size, progress: (d, _) {
          done = d;
          final pct = d * 100 ~/ (file.size == 0 ? 1 : file.size);
          if (pct != shown) {
            shown = pct; // once per percent, not per chunk
            notifyListeners();
          }
        });
      }
      final got = await sha256.bind(into.openRead()).first;
      if (await into.length() != file.size || '$got' != file.sha256) {
        throw UpdateException('The download does not match the signed description, so it was not used');
      }
      await t.prepare(into, m);
      _set(() => phase = UpdatePhase.ready);
      await _afterReady();
    } on Exception catch (e) {
      if (await into.exists()) await into.delete().catchError((_) => into);
      _set(() {
        phase = UpdatePhase.available;
        error = e is NetException ? 'The download failed (${e.message})' : '$e';
        errorShown = true;
      });
    }
  }

  Future<void> _afterReady() async {
    if (mode != 'auto' || needsUser) return;
    if (target!.onClose) {
      // The swap waits for the app to close, so it can be set up now.
      await install(restart: false);
      // Lets CI press "Restart now" in test builds.
      if (isTestBuild && scheduled && Platform.environment['HON_TEST_RESTART'] == '1') await install();
    } else if (!await target!.silent()) {
      _set(() => needsUser = true); // Android will ask: let the user start it
    }
  }

  /// Installs the prepared version. Linux: swapped in once Hon closes,
  /// or now with [restart]. Android: the system installer takes over.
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

  /// Android reported how an install went (the app is closed on success).
  void installResult(String status, String message) => _set(() {
        phase = UpdatePhase.ready;
        needsUser = true;
        if (status == 'failed') {
          error = message.isEmpty ? 'Android did not install the update' : 'Android did not install the update: $message';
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


/// Swaps the release folder once nothing runs from it any more (this copy
/// or another one), then starts the new version if asked to. Run detached by
/// /bin/sh with: bundle staged previous restart-marker lock executable-name.
///
/// The old folder is kept as `previous`, so a bad version can be undone by
/// hand. Only one helper runs per folder (flock, where available).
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

/// A release folder replaced whole once nothing runs from it (the Linux
/// tarball, the Windows zip). The old one is kept as [previous].
abstract class FolderTarget extends UpdateTarget {
  /// The running program, inside the release folder.
  final String exe;

  /// Folders that must not live inside the release folder, or an update
  /// would replace them (the library, settings, cache).
  final List<String> Function() keep;

  FolderTarget(this.exe, {required this.keep});

  String get bundle => p.dirname(exe);
  String get _parent => p.dirname(bundle);
  String side(String what) => p.join(_parent, '.${p.basename(bundle)}.$what');
  String get staged => side('update');
  String get previous => side('previous');
  String get marker => side('restart');

  /// Folder inside the release folder that the helper moves into the new
  /// version (portable Windows data), so [keep] may point into it.
  String? get carried => null;

  Future<void> unpack(File file, Directory into);

  /// Throws when [root] is not a complete build.
  Future<void> check(String root);

  Future<void> startHelper();

  @override
  Future<String?> blocked() async {
    if (!await Directory(p.join(bundle, 'data', 'flutter_assets')).exists()) {
      return 'Hon is not running from a release folder';
    }
    final c = carried;
    for (final d in keep()) {
      if (d.isEmpty) continue;
      final full = p.normalize(p.absolute(d));
      if (c != null && (p.equals(full, c) || p.isWithin(c, full))) continue;
      if (p.equals(full, bundle) || p.isWithin(bundle, full)) {
        return '$d is inside Hon\'s own folder, and an update replaces that folder. Move it elsewhere first';
      }
    }
    for (final d in [_parent, bundle]) {
      final probe = File(p.join(d, '.hon-write-test'));
      try {
        await probe.writeAsString('');
        await probe.delete();
      } on FileSystemException {
        return "Hon can't write to $d, so it can't replace itself";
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
      if (top.length != 1 || top.single is! Directory) throw UpdateException('The update is not laid out as expected');
      final root = top.single.path;
      await check(root);
      final v = await _version(root);
      if (v != m.version) throw UpdateException('The update says it is ${v ?? 'no version'}, not ${m.version}');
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
    if (!await Directory(staged).exists()) return 'The prepared update is gone; check again';
    if (restart) await File(marker).writeAsString('');
    if (!_spawned) {
      try {
        await startHelper();
      } on Exception catch (e) {
        return "Couldn't start the installer ($e)";
      }
      _spawned = true;
    }
    if (restart) exit(0);
    return null;
  }
}

class LinuxTarget extends FolderTarget {
  /// Starts the swap helper; replaced in tests.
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
    if (r.exitCode != 0) throw UpdateException('The update could not be unpacked: ${r.stderr}'.trim());
  }

  @override
  Future<void> check(String root) async {
    // The program keeps its name across versions (the helper starts it by name).
    final program = File(p.join(root, p.basename(exe)));
    if (!await program.exists() || (await program.stat()).mode & 0x40 == 0) {
      throw UpdateException('The update has no ${p.basename(exe)} program');
    }
    if (!await Directory(p.join(root, 'lib')).exists()) throw UpdateException('The update is missing its libraries');
  }

  @override
  Future<void> startHelper() => spawn([bundle, staged, previous, marker, side('lock'), p.basename(exe)]);
}

/// The whole AppImage is one file. Renaming a new one over it is safe while
/// it runs (the running copy keeps the old file open), so the update is in
/// place at once and starts with the next launch.
class AppImageTarget extends UpdateTarget {
  /// The AppImage file, from `$APPIMAGE`.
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
      return "Hon can't write to $dir, so it can't replace itself";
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
      throw UpdateException('The download is not an AppImage');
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
      if (!restart) return 'The prepared update is gone; check again';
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
        return "Couldn't replace ${p.basename(image)} (${e.message})";
      }
    }
    if (restart) {
      await launch(image);
      exit(0);
    }
    return null;
  }
}

/// Folder swap or installer run on Windows, once Hon has exited. Run
/// detached by powershell.exe -File with: mode (swap|setup), the program,
/// the staged folder or installer, previous, restart marker, carried folder
/// name, and a lock name. Unused arguments are `none`: PowerShell drops empty
/// ones and reads a lone `-` as a parameter name.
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
  // Its first act is to open this log; no log means it never got going.
  for (var i = 0; i < 100 && !await log.exists(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  if (!await log.exists()) throw UpdateException("The update helper didn't start (no $scriptFile.log)");
}

String _lockName(String path) => 'HonUpdate-${sha256.convert(utf8.encode(path.toLowerCase())).toString().substring(0, 16)}';

/// Data folder of the portable Windows build, next to the program.
const portableData = 'userdata';

/// The Windows zip. Its settings and library live in [portableData] inside
/// the folder, so they move into each new version.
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
        if (!p.isWithin(into.path, out)) throw UpdateException('The update has a file outside its folder');
        if (f.isFile) {
          await Directory(p.dirname(out)).create(recursive: true);
          await File(out).writeAsBytes(f.content);
        } else {
          await Directory(out).create(recursive: true);
        }
      }
    } on FormatException catch (e) {
      throw UpdateException('The update could not be unpacked ($e)');
    } finally {
      input.closeSync();
    }
  }

  @override
  Future<void> check(String root) async {
    for (final f in [p.basename(exe), 'flutter_windows.dll']) {
      if (!await File(p.join(root, f)).exists()) throw UpdateException('The update has no $f');
    }
  }

  @override
  Future<void> startHelper() =>
      spawn(side('update.ps1'), ['swap', exe, staged, previous, marker, portableData, _lockName(bundle)]);
}

/// The Windows installer build: the new installer runs silently once the app
/// has exited, which keeps the uninstaller and Start menu entry right.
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
      throw UpdateException('The download is not a Windows installer');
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
    if (setup == null || !await File(setup).exists()) return 'The prepared update is gone; check again';
    if (restart) await File(marker).writeAsString('');
    if (!_spawned) {
      try {
        await spawn(p.join(_dir.path, 'update.ps1'), ['setup', exe, setup, 'none', marker, 'none', _lockName(p.dirname(exe))]);
      } on Exception catch (e) {
        return "Couldn't start the installer ($e)";
      }
      _spawned = true;
    }
    if (restart) exit(0);
    return null;
  }
}

/// iOS only lets an IPA be replaced by whatever sideloaded it, so new
/// versions are only announced.
class IosTarget extends UpdateTarget {
  @override
  String? get asset => ReleaseFiles.ios;

  @override
  Future<String?> blocked() async => "iOS doesn't let sideloaded apps replace themselves";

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
  Future<String?> install({required bool restart}) async => "iOS doesn't let sideloaded apps replace themselves";
}

/// Installs through Android's PackageInstaller (`MainActivity.kt`). From
/// Android 12 on, once the user has allowed Hon to install apps, an
/// update of itself can go through without a prompt; otherwise Android asks.
class AndroidTarget extends UpdateTarget {
  static const channel = MethodChannel('hon/update');
  final String cacheDir;
  AndroidTarget(this.cacheDir);

  Directory get _dir => Directory(p.join(cacheDir, 'updates'));

  @override
  String? get asset => ReleaseFiles.android();

  @override
  Future<String?> blocked() async => asset == null ? "There is no build for this phone's processor" : null;

  @override
  Future<String?> tidy(String current) async {
    // An APK is only kept until it's installed; a newer one is downloaded again.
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
    if (info == null || info['ours'] != true) throw UpdateException('The download is not a Hon update');
    if (info['version'] != m.version) throw UpdateException('The download says it is ${info['version']}, not ${m.version}');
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
    if (!await f.exists()) return 'The downloaded update is gone; check again';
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
