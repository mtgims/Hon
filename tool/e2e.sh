#!/usr/bin/env bash
# Runs the end-to-end tests (integration_test/) against Hon built for real.
#   tool/e2e.sh [test file…]              Linux, under a virtual display
#   tool/e2e.sh --android [test file…]    an Android emulator: refuses anything that isn't one
# The app gets its own HOME and no keyring or session bus, so a run never reaches the user's
# data or credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH=$HOME/.local/share/mise/installs/flutter/3.50.2/bin:$PATH
android=0
if [ "${1:-}" = --android ]; then android=1; shift; fi
tests=("$@")
if [ ${#tests[@]} = 0 ]; then
  tests=(integration_test/journey_test.dart)
  [ $android = 1 ] || tests+=(integration_test/memory_linux_test.dart)
fi

if [ $android = 1 ]; then
  export JAVA_HOME=${JAVA_HOME:-$HOME/.local/share/mise/installs/java/temurin-21}
  export ANDROID_HOME=${ANDROID_HOME:-$HOME/Android/Sdk}
  # Emulators name themselves emulator-<port>; a phone never does.
  mapfile -t devices < <(adb devices | awk 'NR>1 && $2=="device" && $1 ~ /^emulator-[0-9]+$/ {print $1}')
  [ ${#devices[@]} = 1 ] || { echo "Need exactly one running emulator (found ${#devices[@]}); phones are never used" >&2; exit 1; }
  [ "$(adb -s "${devices[0]}" shell getprop ro.kernel.qemu | tr -d '\r')" = 1 ] || { echo "${devices[0]} is not an emulator" >&2; exit 1; }
  for t in "${tests[@]}"; do
    # A test presses the device's own buttons by printing the command. On GitHub the default
    # reporter would hold that back until the test has ended.
    HON_E2E=true flutter test --reporter expanded "$t" -d "${devices[0]}" | while IFS= read -r line; do
      printf '%s\n' "$line"
      case "$line" in "adb shell: "*) adb -s "${devices[0]}" shell "${line#adb shell: }" </dev/null >/dev/null 2>&1 || true ;; esac
    done
  done
  exit 0
fi

home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
mkdir -p "$home/data" "$home/run"
chmod 700 "$home/run"
for t in "${tests[@]}"; do
  env HOME="$home" XDG_DATA_HOME="$home/data" XDG_RUNTIME_DIR="$home/run" XDG_CONFIG_HOME="$home/config" \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent HON_NO_KEYRING=1 GDK_BACKEND=x11 FLUTTER_SUPPRESS_ANALYTICS=true \
    PUB_CACHE="${PUB_CACHE:-$HOME/.pub-cache}" RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}" CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}" \
    xvfb-run -a -s '-screen 0 1400x900x24' flutter test "$t" -d linux
done
