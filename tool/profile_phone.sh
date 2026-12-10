#!/usr/bin/env bash
# Samples Hon Test's CPU on a phone for SECONDS (Android's simpleperf; Hon Test is profileable,
# Hon isn't) and lists the functions that kept its UI thread and raster thread busy, Dart ones
# named from the symbols tool/test_apk.sh kept.
#   tool/profile_phone.sh [-s SERIAL] [SECONDS]   (default 20; use Hon Test meanwhile)
# Output: build/profile/<time>/ with perf.data and report.txt.
set -euo pipefail
cd "$(dirname "$0")/.."
adb=(adb)
[ "${1:-}" = -s ] && { adb+=(-s "$2"); shift 2; }
secs=${1:-20}
ndk=$(ls -d "${ANDROID_HOME:-$HOME/Android/Sdk}"/ndk/* | sort -V | tail -1)/simpleperf
sp=$ndk/bin/linux/x86_64/simpleperf
out=build/profile/$(date +%H%M%S)
mkdir -p "$out"

echo "Recording $secs s: use Hon Test now."
"${adb[@]}" shell simpleperf record --app io.reader.hon.test --call-graph fp -f 2000 --duration "$secs" -o /data/local/tmp/hon.perf.data >/dev/null 2>&1
"${adb[@]}" pull /data/local/tmp/hon.perf.data "$out/perf.data" >/dev/null
"${adb[@]}" shell rm -f /data/local/tmp/hon.perf.data

# libapp.so as the phone has it, with the symbols the build kept beside.
lib=$out/symbols
mkdir -p "$lib"
cp build/symbols/test-latest/app.android-arm64.symbols "$lib/libapp.so"
(cd "$out" && python3 "$ndk/binary_cache_builder.py" -i perf.data -lib symbols >/dev/null 2>&1) || true

set +o pipefail
{
  for t in 'io.reader.hon.test' '1.raster' 'DartWorker'; do
    echo "== $t: where its time went (self)"
    (cd "$out" && "$sp" report -i perf.data --symfs binary_cache --comms "$t" --sort dso,symbol --percent-limit 0.7 2>/dev/null | sed -n '/^Overhead/,$p' | head -40)
    echo
  done
  echo "== UI thread, with callers"
  (cd "$out" && "$sp" report -i perf.data --symfs binary_cache --comms 'io.reader.hon.test' --children --sort symbol --percent-limit 3 2>/dev/null | sed -n '/^Children/,$p' | head -60)
} | sed -E 's#/data/app/[^ ]*/lib/arm64-v8a/##; s#/(apex|system|vendor)/[^ ]*/(lib[^/ ]+\.so)#\2#' > "$out/report.txt"
cat "$out/report.txt"
echo "Saved $out"
