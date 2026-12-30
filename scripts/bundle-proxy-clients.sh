#!/bin/bash
set -euo pipefail

if [[ $# != 2 ]]; then
    printf 'Использование: %s APP_PATH CACHE_PATH\n' "$0" >&2
    exit 2
fi

app=$1
cache=$2
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
helpers="$app/Contents/Helpers"
licenses="$app/Contents/Resources/ThirdParty"
mkdir -p "$cache" "$helpers" "$licenses"
scratch=$(mktemp -d "$cache/.fetch.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

verify() {
    local file=$1 expected=$2 actual
    actual=$(/usr/bin/shasum -a 256 < "$file")
    [[ "${actual%% *}" == "$expected" ]]
}

fetch() {
    local name=$1 source=$2 expected=$3
    if [[ -f "$cache/$name" ]] && verify "$cache/$name" "$expected"; then
        return
    fi
    /usr/bin/curl -q --proto '=https' --proto-redir '=https' -fLsS \
        --retry 2 --connect-timeout 10 --max-time 120 --output "$scratch/$name" "$source"
    if ! verify "$scratch/$name" "$expected"; then
        printf 'Не совпал SHA-256 для %s\n' "$name" >&2
        return 1
    fi
    mv -f "$scratch/$name" "$cache/$name"
}

shadowsocks='shadowsocks-v1.25.0.aarch64-apple-darwin.tar.xz'
hysteria='hysteria-v2.14.0-darwin-arm64'
fetch "$shadowsocks" \
    "https://github.com/shadowsocks/shadowsocks-rust/releases/download/v1.25.0/$shadowsocks" \
    58e0caf0cc9266c4ea226f38aa20fb28c1be12efc87a73cf5903197867555208
fetch "$hysteria" \
    'https://github.com/HyNetworks/hysteria/releases/download/app%2Fv2.14.0/hysteria-darwin-arm64' \
    c68aa6677f15e572f997b346bcdf193b45a9dc9071b7e9555efffc8694c5ec05

member=$(/usr/bin/tar -tf "$cache/$shadowsocks" | /usr/bin/awk -F/ '$NF == "sslocal" { print }')
[[ -n "$member" ]]
/usr/bin/tar -xOf "$cache/$shadowsocks" "$member" > "$scratch/sslocal"
/usr/bin/install -m 755 "$scratch/sslocal" "$helpers/sslocal"
/usr/bin/install -m 755 "$cache/$hysteria" "$helpers/hysteria"
/usr/bin/codesign --force --sign - "$helpers/sslocal"
/usr/bin/codesign --force --sign - "$helpers/hysteria"
/usr/bin/codesign --verify --strict "$helpers/sslocal"
/usr/bin/codesign --verify --strict "$helpers/hysteria"

cp "$script_dir/../Resources/ThirdParty/shadowsocks-rust-LICENSE.txt" "$licenses/"
cp "$script_dir/../Resources/ThirdParty/hysteria-LICENSE.txt" "$licenses/"
