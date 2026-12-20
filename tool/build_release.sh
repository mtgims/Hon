#!/usr/bin/env bash
# Builds release files from a neutral folder, so nothing in them names the
# person or machine that built them (paths end up in RUNPATHs and snapshots).
#
#   tool/build_release.sh [--ref REF] [--ci DIR] [android] [linux]
#
# Defaults: HEAD, both platforms. Only committed files are built.
# Output: dist/<version>/ with the APKs, a Linux tarball and AppImage,
# RELEASE_NOTES.md (from CHANGELOG.md), update.json + update.json.sig (what
# installed copies read to update themselves) and SHA256SUMS. The version must
# be released in CHANGELOG.md first: dart run tool/changelog.dart release <version>.
#
# Windows and iOS are built by GitHub Actions (.github/workflows/build.yml) on
# the pushed tag. Download that run's "windows" and "ios" artifacts into a
# folder and pass it as --ci: they are checked against this commit, scanned,
# and listed in the same signed update.json.
#
# File names carry no version and must never change: installed copies look
# for exactly these names under releases/latest/download/.
#
# update.json is signed with ~/.config/hon/update-key.pem (Ed25519);
# the app only installs updates signed by a key in trustedUpdateKeys
# (lib/core/update_manifest.dart). Back that file up: without it, the next
# release can't update existing Linux installs by itself.
#
# The finished files are scanned for $HOME, this repo's path, /home/ and any
# words listed one per line in ~/.config/hon/private-words. Any hit fails the
# build.
#
# Environment (all optional):
#   HON_BUILD_DIR   neutral folder (default /tmp/hon)
#   FLUTTER_ROOT          Flutter SDK (default the mise 3.50.2 install)
#   JAVA_HOME             JDK 21 (default the mise temurin-21 install)
#   ANDROID_HOME          Android SDK (default ~/Android/Sdk)
#   HON_UPDATE_KEY  update signing key (default ~/.config/hon/update-key.pem)
set -euo pipefail

ref=HEAD
ci=
targets=()
while [ $# -gt 0 ]; do
  case "$1" in
    --ref) ref="$2"; shift 2 ;;
    --ci) ci=$(realpath "$2"); shift 2 ;;
    android|linux) targets+=("$1"); shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ ${#targets[@]} -eq 0 ] && targets=(android linux)

update_key=${HON_UPDATE_KEY:-$HOME/.config/hon/update-key.pem}
if [ ! -f "$update_key" ]; then
  echo "No update signing key at $update_key. To create one (once, then back it up):" >&2
  echo "  (umask 077; openssl genpkey -algorithm ed25519 -out $update_key)" >&2
  echo "  openssl pkey -in $update_key -pubout -outform DER | tail -c 32 | base64" >&2
  echo "and put the printed public key in trustedUpdateKeys." >&2
  exit 1
fi

repo=$(git rev-parse --show-toplevel)
cd "$repo"
commit=$(git rev-parse --verify "$ref^{commit}")
[ -n "$(git status --porcelain --untracked-files=no)" ] &&
  echo "Note: uncommitted changes are not included; building $ref (${commit:0:7})." >&2

version=$(git show "$commit:pubspec.yaml" | sed -n 's/^version: *\([^+ ]*\).*/\1/p')
[ -n "$version" ] || { echo "No version in pubspec.yaml" >&2; exit 1; }
[ "$(git rev-parse -q --verify "refs/tags/v$version^{commit}")" = "$commit" ] ||
  echo "Note: $ref isn't tagged v$version yet (dart run tool/changelog.dart tag)." >&2

flutter_root=${FLUTTER_ROOT:-$HOME/.local/share/mise/installs/flutter/3.50.2}
jdk=${JAVA_HOME:-$HOME/.local/share/mise/installs/java/temurin-21}
android_home=${ANDROID_HOME:-$HOME/Android/Sdk}
work=${HON_BUILD_DIR:-/tmp/hon}
case "$work" in "$HOME"*|*/home/*) echo "HON_BUILD_DIR must be outside home" >&2; exit 1 ;; esac

# Fresh copy of the committed tree. The JDK is linked in, because its path is
# baked into libdartjni's RUNPATH on Linux.
rm -rf "$work"
mkdir -p "$work"
git archive "$commit" | tar -x -C "$work" --one-top-level=src
ln -s "$jdk" "$work/jdk"
# Cargo's home too: rustc keeps the paths of the crates it compiles (panic
# messages), and they sit under it.
ln -s "${CARGO_HOME:-$HOME/.cargo}" "$work/cargo"

export PATH="$flutter_root/bin:$PATH" JAVA_HOME="$work/jdk" ANDROID_HOME="$android_home" CARGO_HOME="$work/cargo"
cd "$work/src"
flutter pub get >/dev/null

out="$repo/dist/$version"
rm -rf "$out"
mkdir -p "$out"

# Every release has its changelog entry; its notes go next to the files.
dart run tool/changelog.dart check
dart run tool/changelog.dart notes "$version" > "$out/RELEASE_NOTES.md"
commit_time=$(git -C "$repo" show -s --format=%ct "$commit")

# Builds made here update themselves (lib/core/updates.dart); other builds don't.
define=--dart-define=HON_UPDATES=true

# Anything this small is a broken build; the updater would happily install it.
min_size=$((8 * 1024 * 1024))
check_size() {
  local size
  size=$(stat -c %s "$1")
  if [ "$size" -lt "$min_size" ]; then
    echo "$1 is only $size bytes; that is not a whole build." >&2
    exit 1
  fi
}

# Pinned tools for the AppImage, cached outside the repo.
tools="${XDG_CACHE_HOME:-$HOME/.cache}/hon"
fetch() { # url sha256 name
  local f="$tools/$3"
  if [ ! -f "$f" ] || ! echo "$2  $f" | sha256sum -c --status; then
    mkdir -p "$tools"
    curl -fsSL -o "$f.part" "$1"
    echo "$2  $f.part" | sha256sum -c --status || { echo "$3 does not match its pinned hash" >&2; rm -f "$f.part"; exit 1; }
    mv "$f.part" "$f"
    chmod 755 "$f"
  fi
  echo "$f"
}

appimage() { # release folder
  local dir="$work/AppDir" tool runtime
  tool=$(fetch https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage \
    ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0 appimagetool-1.9.1)
  runtime=$(fetch https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64 \
    2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d runtime-20251108)
  rm -rf "$dir"
  mkdir -p "$dir"
  cp -a "$1" "$dir/hon"
  cp linux/runner/resources/app_icon.png "$dir/hon.png"
  ln -s hon.png "$dir/.DirIcon"
  cat > "$dir/AppRun" <<'APPRUN'
#!/bin/sh
here=$(dirname "$(readlink -f "$0")")
exec "$here/hon/hon" "$@"
APPRUN
  chmod 755 "$dir/AppRun"
  # StartupWMClass is the GTK application id (linux/CMakeLists.txt).
  cat > "$dir/hon.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Hon
Comment=Read your manga and comics
Exec=hon %u
Icon=hon
Terminal=false
Categories=Graphics;Viewer;
StartupWMClass=io.reader.hon
MimeType=x-scheme-handler/hon;
DESKTOP
  find "$dir" -exec touch -h -d "@$commit_time" {} +
  SOURCE_DATE_EPOCH=$commit_time APPIMAGE_EXTRACT_AND_RUN=1 ARCH=x86_64 \
    "$tool" --no-appstream --runtime-file "$runtime" "$dir" "$out/hon-linux-x64.AppImage" >/dev/null
  check_size "$out/hon-linux-x64.AppImage"
}

for t in "${targets[@]}"; do
  case "$t" in
  android)
    flutter build apk --release --split-per-abi "$define"
    signer=$(ls -d "$android_home"/build-tools/*/ | sort -V | tail -1)apksigner
    for f in build/app/outputs/flutter-apk/app-*-release.apk; do
      abi=$(basename "$f" | sed 's/^app-\(.*\)-release\.apk$/\1/')
      dn=$("$signer" verify --print-certs "$f" 2>/dev/null | sed -n 's/^Signer #1 certificate DN: //p')
      case "$dn" in
        ""|*"Android Debug"*)
          echo "$f is signed with the debug key ($dn). Set up the release key first." >&2; exit 1 ;;
      esac
      check_size "$f"
      cp "$f" "$out/hon-android-$abi.apk"
    done
    ;;
  linux)
    flutter build linux --release "$define"
    stage="$work/stage/hon"
    mkdir -p "$(dirname "$stage")"
    cp -a build/linux/x64/release/bundle "$stage"
    tar -C "$(dirname "$stage")" --sort=name --owner=0 --group=0 --numeric-owner \
      --mtime="@$commit_time" -czf "$out/hon-linux-x64.tar.gz" "$(basename "$stage")"
    check_size "$out/hon-linux-x64.tar.gz"
    appimage "$stage"
    ;;
  esac
done

if [ -n "$ci" ]; then
  incoming="$work/ci"
  rm -rf "$incoming"
  mkdir -p "$incoming"
  for f in "$ci"/*; do
    case "$(basename "$f")" in
      windows.zip|ios.zip) unzip -q -o "$f" -d "$incoming" ;;
      *) cp -a "$f" "$incoming/" ;;
    esac
  done
  for kind in windows ios; do
    info="$incoming/BUILD_INFO-$kind"
    [ -f "$info" ] || { echo "No $kind build in $ci (BUILD_INFO-$kind is missing)" >&2; exit 1; }
    built=$(sed -n 's/^commit=//p' "$info")
    [ "$built" = "$commit" ] || { echo "The $kind build is of commit ${built:0:7}, not ${commit:0:7}" >&2; exit 1; }
    grep -qx "version=$version" "$info" || { echo "The $kind build is not version $version" >&2; exit 1; }
  done
  check_inside() { # archive, path inside it
    unzip -p "$1" "$2" 2>/dev/null | grep -q "^version: *$version" ||
      { echo "$(basename "$1") has no $2 for version $version" >&2; exit 1; }
  }
  check_inside "$incoming/hon-windows-x64.zip" Hon/data/flutter_assets/pubspec.yaml
  unzip -l "$incoming/hon-windows-x64.zip" Hon/hon.exe >/dev/null ||
    { echo "hon-windows-x64.zip has no Hon/hon.exe" >&2; exit 1; }
  check_inside "$incoming/hon-ios.ipa" Payload/Runner.app/Frameworks/App.framework/flutter_assets/pubspec.yaml
  for f in hon-windows-x64.zip hon-windows-x64-setup.exe hon-ios.ipa; do
    [ -f "$incoming/$f" ] || { echo "$f is missing from $ci" >&2; exit 1; }
    check_size "$incoming/$f"
    cp "$incoming/$f" "$out/"
  done
fi

# What installed copies read to update themselves (scanned below like the rest).
dart run tool/update_manifest.dart write "$out" "$version"

# Scan everything that will be published, unpacked.
words=("$HOME" "$repo")
extra="$HOME/.config/hon/private-words"
[ -f "$extra" ] && while IFS= read -r w; do [ -n "$w" ] && words+=("$w"); done < "$extra"

scan="$work/scan"
mkdir -p "$scan"
for f in "$out"/*; do
  d="$scan/$(basename "$f")"
  mkdir -p "$d"
  case "$f" in
    *.apk|*.zip|*.ipa) unzip -q "$f" -d "$d" ;;
    *.tar.gz) tar -xzf "$f" -C "$d" ;;
    *.AppImage) cp "$f" "$d/"; (cd "$d" && "$f" --appimage-extract >/dev/null) ;;
    *) cp "$f" "$d/" ;;
  esac
done
pattern=$(printf '%s\n' "${words[@]}")
# Any /home/<name>/ path, but not a web address's (Cronet lists https://www.quad9.net/home/privacy/).
hits=$( { grep -r -a -l -F -f <(echo "$pattern") "$scan"
  grep -r -a -l -E '(^|[^A-Za-z0-9._~%-])/home/[^/[:space:]]+/' "$scan"; } | sort -u | sed "s|^$scan/||" || true)
if [ -n "$hits" ]; then
  echo "Personal strings found in the build (files kept in $out for inspection):" >&2
  echo "$hits" >&2
  exit 1
fi

# Sign update.json, then check it the way the app will.
openssl pkeyutl -sign -inkey "$update_key" -rawin -in "$out/update.json" | base64 -w0 > "$out/update.json.sig"
dart run tool/update_manifest.dart verify "$out" "$version"

(cd "$out" && sha256sum -- * > SHA256SUMS)
echo
echo "Release files for $version (${commit:0:7}) in $out:"
ls -l "$out"
echo
if [ -z "$ci" ]; then
  echo "No Windows or iOS files (--ci): installed Windows and iOS copies would find"
  echo "this release without a download for them. Fine for a rehearsal, not a release."
  echo
fi
echo "To publish: create a *draft* release for tag v$version, paste RELEASE_NOTES.md as"
echo "its text, upload every other file in $out, then publish it. Installed copies"
echo "only see the release once it is published and marked latest."
