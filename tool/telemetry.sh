#!/usr/bin/env bash
# Pulls Hon Test's telemetry (lib/core/telemetry.dart) from a phone and summarises it: what
# stalled the UI thread and what was running then, slow frames by page, slow work, memory.
#   tool/telemetry.sh [-s SERIAL] [--since MINUTES] [--clear]
# Files land in build/telemetry/<serial>/. --clear deletes them on the phone after pulling.
set -euo pipefail
cd "$(dirname "$0")/.."
adb=(adb)
serial=$(adb get-serialno)
since=0
clear=0
while [ $# -gt 0 ]; do
  case "$1" in
    -s) adb+=(-s "$2"); serial=$2; shift 2 ;;
    --since) since=$2; shift 2 ;;
    --clear) clear=1; shift ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done
dir=/sdcard/Android/data/io.reader.hon.test/files/telemetry
out=build/telemetry/$serial
mkdir -p "$out"
"${adb[@]}" pull "$dir/." "$out" >/dev/null
[ $clear = 1 ] && "${adb[@]}" shell rm -f "$dir/*.jsonl"
python3 -I tool/telemetry_report.py --since "$since" "$out"/*.jsonl
