#!/bin/bash
# Run both SSH payloads with temporary paths, fake systemd, downloads and sockets.
set -euo pipefail
cd "$(dirname "$0")/.."
sandbox=$(mktemp -d)
export sandbox
trap 'rm -rf -- "$sandbox"' EXIT
mkdir -p "$sandbox"/{opt,run,etc/systemd/system/multi-user.target.wants}
cat > "$sandbox/mock" <<'MOCK'
flock() { :; }
xz() { :; }
uname() { echo x86_64; }
stat() {
    case $2 in
        %u:%a) echo 0:755 ;;
        %a) if [[ -e "$sandbox/wide-${4##*/}" ]]; then echo 644; else echo 600; fi ;;
        *) echo 0:1 ;;
    esac
}
curl() { printf 'binary' > "$work/asset"; }
tar() { if [[ $1 == -tJf ]]; then echo ssserver; else printf 'binary'; fi; }
sha256sum() {
    if [[ $1 == --status ]]; then cat >/dev/null; return; fi
    shasum -a 256 "$@"
}
ss() { if [[ -e $sandbox/active ]]; then echo 'pid=42,'; fi; }
systemctl() {
    case $1 in
        --version) echo 'systemd 249 fixture' ;;
        enable|start) touch "$sandbox/active"; echo start >> "$sandbox/log" ;;
        is-active) [[ -e $sandbox/active ]] ;;
        stop|disable) rm -f "$sandbox/active"; echo stop >> "$sandbox/log" ;;
        daemon-reload) echo reload >> "$sandbox/log" ;;
        show)
            case $2 in
                --property=MainPID) if [[ -e $sandbox/active ]]; then echo 42; else echo 0; fi ;;
                --property=ActiveState) if [[ -e $sandbox/active ]]; then echo active; else echo inactive; fi ;;
                --property=LoadState) if [[ -e $unit_file ]]; then echo loaded; else echo not-found; fi ;;
                --property=FragmentPath) echo "$unit_file" ;;
                --property=Names) echo "$unit" ;;
            esac ;;
        *) return 1 ;;
    esac
}
MOCK
for op in setup remove; do
    sed -e '/^(( EUID == 0 ))/,/^done$/c\
source "$sandbox/mock"
' -e 's@/opt@$sandbox/opt@g;s@/etc/systemd@$sandbox/etc/systemd@g;s@/run/@$sandbox/run/@g' \
        "Resources/$op-vps-proxy.sh" > "$sandbox/$op"
    grep -q '^source "$sandbox/mock"' "$sandbox/$op"
done

setup() { bash "$sandbox/setup" "$kind" 24443 "$@"; }
remove() { bash "$sandbox/remove" "$kind" 24443 "$hash"; }
blocked() {
    local prior result
    prior=$(cat "$sandbox/log")
    if result=$("$@"); then echo "Unexpected success: $*"; exit 1; fi
    [[ $result == *'AG_ERROR '* && $(cat "$sandbox/log") == "$prior" ]]
}

for kind in hysteria shadowsocks; do
    root="$sandbox/opt/antigravity-proxy-$kind"
    unit="$sandbox/etc/systemd/system/antigravity-proxy-$kind.service"
    setup | grep 'AG_RESULT ' >/dev/null
    hash=$(shasum -a 256 "$root/credential" | cut -d' ' -f1)
    if [[ $kind == hysteria ]]; then
        grep -qx 'Environment=HYSTERIA_DISABLE_UPDATE_CHECK=true' "$unit"
    else
        ! grep -q HYSTERIA "$unit"
    fi
    [[ -s $root/manifest.sha256 ]]
    setup | grep 'AG_STAGE existing' >/dev/null
    for file in credential server.key server.json server.yaml; do
        [[ -e "$root/$file" ]] || continue
        touch "$sandbox/wide-$file"
        blocked setup
        rm "$sandbox/wide-$file"
    done
    for file in "$root"/* "$unit"; do
        cp "$file" "$sandbox/original"
        echo edit >> "$file"
        blocked setup
        blocked remove
        mv "$sandbox/original" "$file"
    done
    rm "$root/manifest.sha256"
    blocked setup
    blocked remove
    echo "antigravity-proxy-v1 $kind 24443" > "$root/owner"
    setup | grep 'AG_RESULT ' >/dev/null
    blocked remove
    rm "$sandbox/active"
    blocked setup
    touch "$sandbox/active"
    if [[ $kind == hysteria ]]; then
        cp "$unit" "$sandbox/new-unit"
        grep -v HYSTERIA "$sandbox/new-unit" > "$unit"
        shasum -a 256 "$unit" > "$root/unit.sha256"
        setup | grep 'AG_RESULT ' >/dev/null
        blocked setup --adopt-reviewed-v1
        mv "$sandbox/new-unit" "$unit"
        shasum -a 256 "$unit" > "$root/unit.sha256"
    fi
    setup --adopt-reviewed-v1 | grep 'Migration complete' >/dev/null
    [[ -s $root/manifest.sha256 ]]
    # Simulate interruption just after removing the first file.
    rm "$sandbox/active" "$root/proxy"
    digest=$(shasum -a 256 "$root/manifest.sha256" | cut -d' ' -f1)
    echo "antigravity-proxy-remove-v2 $kind 24443 $hash $digest" > "$root/.removal"
    cp "$root/fingerprint" "$sandbox/saved"
    echo edit >> "$root/fingerprint"
    blocked remove
    mv "$sandbox/saved" "$root/fingerprint"
    remove | grep -qx "AG_REMOVED $kind 24443"
    setup | grep 'AG_RESULT ' >/dev/null
    hash=$(shasum -a 256 "$root/credential" | cut -d' ' -f1)
    remove | grep -qx "AG_REMOVED $kind 24443"
    [[ ! -e $root && ! -e $unit ]]
    remove | grep -qx "AG_REMOVED $kind 24443"
    echo "$kind OK"
done
