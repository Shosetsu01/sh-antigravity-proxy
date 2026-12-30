#!/bin/bash
set -euo pipefail
version=2.11.2
digest=5bf1bedbee125ed4de7fa2499969976ba5bd8e2a5bd0c2e3a6ad8757178ac528
cd "$(dirname "$0")/.."
mkdir -p .build.noindex
cd .build.noindex
file="Sparkle-$version.tar.xz"
if [[ ! -f $file ]]; then
    tmp=$(mktemp ./sparkle.XXXXXX)
    trap 'rm -f "$tmp"' EXIT
    curl -qfsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 180 \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/$file" -o "$tmp"
    printf '%s  %s\n' "$digest" "$tmp" | shasum -a 256 -c - >/dev/null
    mv "$tmp" "$file"
fi
printf '%s  %s\n' "$digest" "$file" | shasum -a 256 -c - >/dev/null
stage=$(mktemp -d ./sdk.XXXXXX)
tar -xf "$file" -C "$stage"
echo "$PWD/$stage"
