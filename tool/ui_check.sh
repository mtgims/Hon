#!/usr/bin/env bash
# The UI audit of a few pages in four layouts, with a picture of each: for while a screen is being
# changed. The whole audit is part of `flutter test`.
#   tool/ui_check.sh 'Library, empty|First start' [layout…]   e.g. tablet desktop-640
# Pages are named as in test/ui_audit_test.dart; the pictures go to build/ui_check/<layout>.
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -gt 0 ] || { sed -n '2,5p' "$0"; exit 2; }
pages=$1; shift
[ $# -gt 0 ] || set -- desktop-1400 android ios android-es-light-large-text
files=()
for l in "$@"; do files+=("test/ui_audit/${l//-/_}_test.dart"); done
files=("${files[@],,}")
rm -rf build/ui_check
AUDIT_ONLY=$pages AUDIT_SHOTS=$PWD/build/ui_check flutter test --no-pub -j 4 "${files[@]}"
find build/ui_check -name '*.png' | sort
