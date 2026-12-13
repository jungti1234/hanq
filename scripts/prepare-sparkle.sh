#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
archive=$(python3 -B scripts/sparkle_cache.py)
root="$PWD/.build/dependencies"
version=${archive##*/Sparkle-}
version=${version%.tar.xz}
mkdir -p "$root"
if [[ ! -d "$root/sparkle-$version/Sparkle.framework" ]]; then
  stage=$(mktemp -d "$root/extract.XXXXXX")
  trap 'rm -rf "$stage"' EXIT
  tar -xf "$archive" -C "$stage"
  mv "$stage" "$root/sparkle-$version"
fi
printf '%s\n' "$root/sparkle-$version"
