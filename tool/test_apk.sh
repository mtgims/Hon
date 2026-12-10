#!/usr/bin/env bash
# Builds "Hon Test" (io.reader.hon.test) for arm64 and installs it on a phone beside the
# owner's Hon. Its own data, never updates itself, so the owner's Hon and library are never
# touched. Signed like releases when ~/.config/hon/key.properties is there.
#   tool/test_apk.sh [-s SERIAL] [--no-install] [--dart-define=…]   e.g. --dart-define=HON_FRAMES=true
# Output: dist/test/hon-test-<commit>.apk
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH=$HOME/.local/share/mise/installs/flutter/3.50.2/bin:$PATH
export JAVA_HOME=${JAVA_HOME:-$HOME/.local/share/mise/installs/java/temurin-21}
export ANDROID_HOME=${ANDROID_HOME:-$HOME/Android/Sdk}

adb=(adb)
install=1
defines=()
while [ $# -gt 0 ]; do
  case "$1" in
    -s) adb+=(-s "$2"); shift 2 ;;
    --no-install) install=0; shift ;;
    --dart-define=*) defines+=("$1"); shift ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

# Telemetry (lib/core/telemetry.dart) is always on here; symbols stay on this PC for the profiler.
commit=$(git rev-parse --short HEAD)$(git diff --quiet HEAD || echo +)
symbols=build/symbols/test-$commit
HON_TEST_APP=true flutter build apk --release --split-per-abi --target-platform android-arm64 \
  --split-debug-info="$symbols" --dart-define=HON_TEST_APP=true --dart-define=HON_TELEMETRY=true --dart-define=HON_COMMIT="$commit" "${defines[@]}"
apk=build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
aapt2=$(ls -d "$ANDROID_HOME"/build-tools/*/aapt2 | sort -V | tail -1)
pkg=$("$aapt2" dump packagename "$apk")
# Never install anything else: the real package over the owner's could wipe their Hon.
[ "$pkg" = io.reader.hon.test ] || { echo "Built $pkg, not io.reader.hon.test; not installing" >&2; exit 1; }
mkdir -p dist/test
out=dist/test/hon-test-$(git rev-parse --short HEAD).apk
cp "$apk" "$out"
ln -sfn "$(basename "$symbols")" build/symbols/test-latest
echo "Built $out ($pkg)"
[ $install = 1 ] || exit 0
"${adb[@]}" install -r "$out"
