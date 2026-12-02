#!/usr/bin/env bash
# Packs build/windows/x64/runner/Release into the portable zip and the
# installer. Runs on Windows in Git Bash (7-Zip and Inno Setup), as the CI does:
#   tool/windows_package.sh <out-dir>
set -euo pipefail

out=$(realpath -m "$1")
version=$(sed -n 's/^version: *\([^+ ]*\).*/\1/p' pubspec.yaml)
bundle=build/windows/x64/runner/Release
[ -f "$bundle/hon.exe" ] || { echo "No $bundle/hon.exe: run flutter build windows first" >&2; exit 1; }

mkdir -p "$out"
stage=$(mktemp -d)
cp -r "$bundle" "$stage/Hon"
rm -f "$out/hon-windows-x64.zip"
(cd "$stage" && 7z a -tzip -mx=9 -bso0 "$(cygpath -w "$out/hon-windows-x64.zip")" Hon)
rm -rf "$stage"

iscc=$(command -v iscc || echo "/c/Program Files (x86)/Inno Setup 6/ISCC.exe")
if [ ! -x "$iscc" ]; then
  choco install innosetup -y --no-progress >/dev/null
  iscc="/c/Program Files (x86)/Inno Setup 6/ISCC.exe"
fi
MSYS_NO_PATHCONV=1 "$iscc" /Q "/DAppVersion=$version" "/DBundle=$(cygpath -w "$PWD/$bundle")" \
  "/DOut=$(cygpath -w "$out")" windows/installer/hon.iss
ls -l "$out"
