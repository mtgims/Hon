#!/usr/bin/env bash
# Looks up every package in the lock files (pubspec.lock, Cargo.lock) in the public list of known
# security holes, https://osv.dev, and fails if one is there. Sends package names and versions only.
# Linux x86_64. Libraries copied into the repository (*/third_party) aren't covered.
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.8.1
sha256=57f5f728d1d2e5fe74c38e9e900d3ce707316b206360cfc3a798eb997d183b1f
dir=${XDG_CACHE_HOME:-$HOME/.cache}/hon-tools
scanner=$dir/osv-scanner-$version
if ! echo "$sha256  $scanner" | sha256sum --check --status 2>/dev/null; then
  mkdir -p "$dir"
  curl --fail --silent --show-error --location --max-time 120 -o "$scanner.part" \
    "https://github.com/google/osv-scanner/releases/download/v$version/osv-scanner_linux_amd64"
  echo "$sha256  $scanner.part" | sha256sum --check --quiet
  chmod +x "$scanner.part"
  mv "$scanner.part" "$scanner"
fi
locks=()
while IFS= read -r f; do locks+=(--lockfile "$f"); done < <(git ls-files '*pubspec.lock' '*Cargo.lock')
[ ${#locks[@]} -gt 0 ] || { echo "No lock files found" >&2; exit 1; }
"$scanner" scan source "${locks[@]}"
