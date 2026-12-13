# Self-update with the real Windows builds from the windows-update-test job:
# 99.0.0 installed (portable and installer), 99.0.1 in a mirror folder. Each is
# updated once by closing the app and once by "Restart now" (HON_TEST_RESTART,
# honoured only by test builds).
#   pwsh tool/windows_e2e.ps1 -Install test/install -Mirror test/mirror -Work <empty dir>
param([string]$Install, [string]$Mirror, [string]$Work)
$ErrorActionPreference = 'Stop'
$Install = (Resolve-Path $Install).Path
$Mirror = (Resolve-Path $Mirror).Path
New-Item -ItemType Directory -Force $Work | Out-Null
$env:HON_NO_KEYRING = '1'
$installed = Join-Path $env:LOCALAPPDATA 'Programs\Hon'
$appData = @((Join-Path $env:APPDATA 'Hon'), (Join-Path $env:LOCALAPPDATA 'Hon'))

function WaitFor([scriptblock]$Cond, [int]$Seconds, [string]$What) {
  $end = (Get-Date).AddSeconds($Seconds)
  while (-not (& $Cond)) {
    if ((Get-Date) -gt $end) { throw "Timed out: $What" }
    Start-Sleep -Milliseconds 500
  }
  "ok: $What"
}

function Version([string]$Folder) {
  $f = Join-Path $Folder 'data\flutter_assets\pubspec.yaml'
  if (Test-Path -LiteralPath $f) { (Select-String -LiteralPath $f -Pattern '^version: *([^+ ]+)').Matches[0].Groups[1].Value }
}

# No BOM: the app's JSON reader would refuse it.
function WriteSettings([string]$Dir) {
  New-Item -ItemType Directory -Force $Dir | Out-Null
  $json = @{ 'update.url' = $Mirror; 'update.mode' = 'auto'; 'update.every' = '0'; 'about.whatsNew' = $false } | ConvertTo-Json
  [IO.File]::WriteAllText((Join-Path $Dir 'settings.json'), $json)
}

function Running([string]$Exe) {
  @(Get-Process hon -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $Exe }).Count -gt 0
}

function StopApp {
  Get-Process hon -ErrorAction SilentlyContinue | Stop-Process -Force
  WaitFor { -not (Get-Process hon -ErrorAction SilentlyContinue) } 30 'app stopped' | Out-Null
}

function HelperLogs { Get-ChildItem -Force -Recurse -Filter '*.ps1.log' -Path (@($Work) + $appData) -ErrorAction SilentlyContinue }

function Portable([bool]$Restart) {
  $dir = Join-Path $Work ($(if ($Restart) { 'portable-restart' } else { 'portable-close' }))
  Expand-Archive (Join-Path $Install 'hon-windows-x64.zip') $dir
  $app = Join-Path $dir 'Hon'
  $exe = Join-Path $app 'hon.exe'
  WriteSettings (Join-Path $app 'userdata')
  $env:HON_TEST_RESTART = $(if ($Restart) { '1' } else { '' })
  Start-Process $exe -WorkingDirectory $app
  if ($Restart) {
    WaitFor { (Version $app) -eq '99.0.1' } 180 'portable, Restart now: swapped to 99.0.1'
    WaitFor { Running $exe } 60 'portable, Restart now: 99.0.1 started again'
    StopApp
  } else {
    WaitFor { Test-Path -LiteralPath (Join-Path $dir '.Hon.update.ps1.log') } 180 'portable: helper waiting'
    if ((Version $app) -ne '99.0.0') { throw 'portable: swapped before the app closed' }
    StopApp
    WaitFor { (Version $app) -eq '99.0.1' } 120 'portable, closed: swapped to 99.0.1'
  }
  if (-not (Test-Path -LiteralPath (Join-Path $dir '.Hon.previous'))) { throw 'portable: no .Hon.previous' }
  if (-not (Test-Path -LiteralPath (Join-Path $app 'userdata\settings.json'))) { throw 'portable: userdata was not carried over' }
}

function Installer([bool]$Restart) {
  $setup = Start-Process (Join-Path $Install 'hon-windows-x64-setup.exe') -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-' -Wait -PassThru
  if ((Version $installed) -ne '99.0.0') { throw "installer: 99.0.0 not installed (setup exit $($setup.ExitCode))" }
  WriteSettings (Join-Path $env:APPDATA 'Hon\Hon')
  $exe = Join-Path $installed 'hon.exe'
  $env:HON_TEST_RESTART = $(if ($Restart) { '1' } else { '' })
  Start-Process $exe -WorkingDirectory $installed
  if ($Restart) {
    WaitFor { (Version $installed) -eq '99.0.1' } 240 'installer, Restart now: 99.0.1 installed'
    WaitFor { Running $exe } 60 'installer, Restart now: 99.0.1 started again'
    StopApp
  } else {
    WaitFor { HelperLogs | Where-Object { $_.Directory.Name -eq 'updates' } } 180 'installer: helper waiting'
    StopApp
    WaitFor { (Version $installed) -eq '99.0.1' } 180 'installer, closed: 99.0.1 installed'
  }
}

$failed = $false
try {
  Portable $false
  Portable $true
  Installer $false
  Installer $true
} catch {
  $failed = $true
  "FAILED: $_"
} finally {
  try { StopApp } catch { "could not stop the app: $_" }
  foreach ($log in HelperLogs) { "===== $($log.FullName)"; Get-Content -LiteralPath $log.FullName }
  "===== files"
  Get-ChildItem -Force -Recurse -Depth 2 -Path (@($Work, $installed) + $appData) -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notmatch '\\data\\flutter_assets\\' } | ForEach-Object { $_.FullName }
}
if ($failed) { exit 1 }
