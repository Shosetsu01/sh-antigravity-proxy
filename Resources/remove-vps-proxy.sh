#!/bin/bash
set -Eeuo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
umask 077

fail() { printf 'AG_ERROR %s\n' "$1"; exit 1; }
stage() { printf 'AG_STAGE %s\n' "$1"; }
trap 'fail remove_files' ERR
trap 'fail remove_interrupted' HUP INT TERM
stage remove-preflight

kind=${1-}
port=${2-}
credential_hash=${3-}
[[ $kind == shadowsocks || $kind == hysteria ]] || fail input
[[ $port =~ ^[1-9][0-9]{0,4}$ ]] && (( port >= 1024 && port <= 65535 )) || fail input
[[ $credential_hash =~ ^[0-9a-f]{64}$ ]] || fail input
(( EUID == 0 )) || fail admin
[[ $(uname -s) == Linux && -d /run/systemd/system ]] || fail remove_system
grep -qx 'ID=ubuntu' /etc/os-release && grep -Eq '^VERSION_ID="(22\.04|24\.04)"$' /etc/os-release || fail remove_system
for tool in systemctl flock sha256sum stat readlink cmp; do
    command -v "$tool" >/dev/null || fail remove_system
done

name="antigravity-proxy-$kind"
unit="$name.service"
unit_file="/etc/systemd/system/$unit"
unit_link="/etc/systemd/system/multi-user.target.wants/$unit"
root="/opt/$name"
run_lock="/run/$name.lock"
pending="$root/.removal"
manifest="$root/manifest.sha256"
stamp="antigravity-proxy-remove-v2 $kind $port $credential_hash"
if [[ $kind == shadowsocks ]]; then
    payload=(proxy server.json credential fingerprint)
else
    payload=(proxy server.yaml server.crt server.key credential fingerprint)
fi

exists() { [[ -e $1 || -L $1 ]]; }
property() { systemctl show --property="$1" --value -- "$unit" 2>/dev/null; }
owned_file() {
    [[ -f $1 && ! -L $1 && $(stat -c '%u:%h' -- "$1") == 0:1 ]]
}
valid_link() {
    ! exists "$unit_link" || [[ -L $unit_link && $(readlink -- "$unit_link") == "$unit_file" ]]
}

[[ ! -L /opt && ! -L /etc/systemd/system && ! -L /etc/systemd/system/multi-user.target.wants ]] || fail remove_conflict
if exists "$run_lock"; then owned_file "$run_lock" || fail remove_conflict; fi
exec 9>>"$run_lock"
flock -n 9 || fail remove_locked

if ! exists "$root"; then
    ! exists "$unit_file" && ! exists "$unit_link" || fail remove_conflict
    [[ $(property LoadState) == not-found && $(property ActiveState) == inactive ]] || fail remove_conflict
    stage remove-absent
    printf 'AG_REMOVED %s %s\n' "$kind" "$port"
    exit 0
fi

[[ -d $root && ! -L $root && $(stat -c '%u:%a' -- "$root") == 0:755 ]] || fail remove_conflict
resuming=0
if exists "$pending"; then
    owned_file "$pending" || fail remove_conflict
    digest=$(<"$pending")
    digest=${digest##* }
    [[ $digest =~ ^[0-9a-f]{64}$ && $(<"$pending") == "$stamp $digest" ]] || fail remove_conflict
    resuming=1
fi
if exists "$root/owner" || (( !resuming )); then
    owned_file "$root/owner" || fail remove_conflict
    read -r owner saved_kind saved_port extra < "$root/owner"
    [[ $owner != antigravity-proxy-v1 ]] || fail legacy_service
    [[ $owner == antigravity-proxy-v2 && $saved_kind == "$kind" && -z $extra ]] || fail remove_conflict
    [[ $saved_port == "$port" ]] || fail remove_port
fi

tracked=("${payload[@]/#/$root/}" "$root/owner" "$root/unit.sha256" "$unit_file")
validate_manifest() {
    local path line current
    if ! exists "$manifest"; then
        # Interruption after deleting the manifest, before unlinking the final stamp.
        (( resuming )) && ! exists "$unit_link" || fail remove_conflict
        for path in "${tracked[@]}"; do ! exists "$path" || fail remove_conflict; done
        return 0
    fi
    owned_file "$manifest" || fail remove_conflict
    current=$(sha256sum "$manifest") || fail remove_conflict
    current=${current%% *}
    [[ $current == "${digest-$current}" ]] || fail remove_conflict
    digest=$current
    if (( !resuming )); then
        sha256sum "${tracked[@]}" | cmp -s - "$manifest" || fail remove_conflict
        return 0
    fi
    # Never use paths supplied by the manifest. A retry may lack already deleted files.
    for path in "${tracked[@]}"; do
        IFS= read -r line || fail remove_conflict
        if exists "$path"; then
            owned_file "$path" && [[ $(sha256sum "$path") == "$line" ]] || fail remove_conflict
        fi
    done < "$manifest"
}

validate_files() {
    local file allowed item
    shopt -s nullglob dotglob
    for file in "$root"/*; do
        allowed=0
        for item in "${payload[@]}" owner unit.sha256 manifest.sha256 .removal; do
            if [[ $file == "$root/$item" ]]; then allowed=1; break; fi
        done
        (( allowed )) && owned_file "$file" || fail remove_conflict
    done
    shopt -u nullglob dotglob
    valid_link || fail remove_conflict
    if exists "$root/credential"; then
        [[ $(sha256sum -- "$root/credential") == "$credential_hash  $root/credential" ]] || fail remove_credential
    else
        (( resuming )) || fail remove_conflict
    fi
    if exists "$unit_file"; then
        owned_file "$unit_file" && owned_file "$root/unit.sha256" || fail remove_conflict
        [[ $(sha256sum -- "$unit_file") == "$(<"$root/unit.sha256")" ]] || fail remove_conflict
    else
        (( resuming )) || fail remove_conflict
    fi
    validate_manifest
}

validate_files
if (( !resuming )); then
    for item in "${payload[@]}"; do owned_file "$root/$item" || fail remove_conflict; done
fi

if exists "$unit_file"; then
    [[ $(property LoadState) == loaded && $(property FragmentPath) == "$unit_file" && $(property Names) == "$unit" ]] || fail remove_conflict
    for dependency in DropInPaths RequiredBy RequisiteOf ConsistsOf BoundBy PropagatesStopTo; do
        value=$(property "$dependency") || fail remove_system
        [[ -z $value ]] || {
            if [[ $dependency == DropInPaths ]]; then fail remove_conflict; fi
            fail remove_dependencies
        }
    done
    stage remove-stop
    systemctl stop --job-mode=fail -- "$unit" >/dev/null 2>&1 || fail remove_stop
fi
[[ $(property ActiveState) == inactive && $(property MainPID) == 0 ]] || fail remove_stop

# Close the verification gate before changing files, including on an interrupted retry.
validate_files
if (( !resuming )); then
    (set -o noclobber; printf '%s %s\n' "$stamp" "$digest" > "$pending") || fail remove_conflict
fi
stage remove-files
for item in "${payload[@]}"; do rm -f -- "$root/$item"; done
rm -f -- "$unit_link" "$unit_file"
systemctl daemon-reload >/dev/null 2>&1 || fail remove_files
[[ $(property LoadState) == not-found ]] || fail remove_files
rm -f -- "$root/owner" "$root/unit.sha256" "$manifest" "$pending"
rmdir -- "$root"
printf 'AG_REMOVED %s %s\n' "$kind" "$port"
