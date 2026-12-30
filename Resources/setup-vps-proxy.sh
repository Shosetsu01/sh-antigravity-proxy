#!/bin/bash
set -Eeuo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
umask 077

fail() { printf 'AG_ERROR %s\n' "$1"; exit 1; }
stage() { printf 'AG_STAGE %s\n' "$1"; }
trap 'fail install' ERR
stage preflight

kind=${1-}
port=${2-}
adopt=${3-}
[[ -z $adopt || $adopt == --adopt-reviewed-v1 ]] || fail input
[[ $kind == shadowsocks || $kind == hysteria ]] || fail input
[[ $port =~ ^[1-9][0-9]{0,4}$ ]] && (( port >= 1024 && port <= 65535 )) || fail input
(( EUID == 0 )) || fail admin
[[ $(uname -s) == Linux && -d /run/systemd/system ]] || fail system
grep -qx 'ID=ubuntu' /etc/os-release && grep -Eq '^VERSION_ID="(22\.04|24\.04)"$' /etc/os-release || fail system
for tool in systemctl ss flock curl sha256sum openssl cmp stat readlink; do
    command -v "$tool" >/dev/null || fail "missing_$tool"
done
read -r _ systemd_version _ < <(systemctl --version)
[[ $systemd_version =~ ^[0-9]+$ ]] && (( systemd_version >= 247 )) || fail system

case $(uname -m) in
    x86_64)
        ss_arch=x86_64
        ss_hash=8439bf43c324b0fc273e663d0b1f8926fd8f666cbd1e0fd59b35096f0e778e92
        hy_arch=amd64
        hy_hash=fc25edff9948708cb00a4ff01f3bccde677660aca050133bb1ad46c6860362d2
        ;;
    aarch64|arm64)
        ss_arch=aarch64
        ss_hash=2c24915b56a05effdab5898848bacfbcb625bc277b18febafc7a3aa45f87f3b0
        hy_arch=arm64
        hy_hash=e7c52241299fe85aba11e9d36e85d8d88ddbb5799ac0e33d272219d20e313bab
        ;;
    *) fail arch ;;
esac
if [[ $kind == shadowsocks ]]; then
    command -v xz >/dev/null && command -v tar >/dev/null || fail missing_xz
    version=1.25.0
    asset="shadowsocks-v$version.$ss_arch-unknown-linux-musl.tar.xz"
    source="https://github.com/shadowsocks/shadowsocks-rust/releases/download/v$version/$asset"
    checksum=$ss_hash
    socket_flags=-Hltnp
    config=server.json
else
    version=2.14.0
    asset="hysteria-linux-$hy_arch"
    source="https://github.com/HyNetworks/hysteria/releases/download/app/v$version/$asset"
    checksum=$hy_hash
    socket_flags=-Hlunp
    config=server.yaml
fi

name="antigravity-proxy-$kind"
unit="$name.service"
unit_file="/etc/systemd/system/$unit"
unit_link="/etc/systemd/system/multi-user.target.wants/$unit"
root="/opt/$name"
run_lock="/run/$name.lock"
manifest="$root/manifest.sha256"
payload=(proxy server.json credential fingerprint)
if [[ $kind == hysteria ]]; then
    payload=(proxy server.yaml server.crt server.key credential fingerprint)
fi
tracked=("${payload[@]/#/$root/}" "$root/owner" "$root/unit.sha256" "$unit_file")
owned_file() { [[ -f $1 && ! -L $1 && $(stat -c '%u:%h' -- "$1") == 0:1 ]]; }
[[ ! -L /opt && ! -L /etc/systemd/system && ! -L /etc/systemd/system/multi-user.target.wants ]] || fail conflict
if [[ -e $run_lock || -L $run_lock ]]; then owned_file "$run_lock" || fail conflict; fi
exec 9>>"$run_lock"
flock -n 9 || fail locked

sockets() { ss "$socket_flags" "sport = :$port"; }
assert_port_free() {
    local listeners
    listeners=$(sockets) || fail system
    [[ -z $listeners ]] || fail occupied
}
is_listening() {
    local pid listeners
    pid=$(systemctl show --property=MainPID --value "$unit" 2>/dev/null) || return 1
    [[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
    listeners=$(sockets) || return 1
    [[ $listeners == *"pid=$pid,"* ]]
}
wait_for_listener() {
    local attempt
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        if systemctl is-active --quiet "$unit" && is_listening; then return 0; fi
        sleep 0.4
    done
    fail start
}
write_config() {
    if [[ $kind == shadowsocks ]]; then
        printf '{"server":"::","server_port":%s,"password":"%s","method":"2022-blake3-aes-128-gcm","mode":"tcp_only"}\n' \
            "$port" "$secret"
    else
        cat <<EOF
listen: ":$port"
tls:
  cert: "/run/credentials/$unit/server.crt"
  key: "/run/credentials/$unit/server.key"
auth:
  type: password
  password: "$secret"
disableUDP: true
EOF
    fi
}
read_profile() {
    secret=$(<"$root/credential")
    fingerprint=$(<"$root/fingerprint")
    [[ $secret =~ ^[A-Za-z0-9+/=]{24,64}$ ]] || fail conflict
    if [[ $kind == hysteria ]]; then
        [[ $fingerprint =~ ^([A-F0-9]{2}:){31}[A-F0-9]{2}$ ]] || fail conflict
    else
        [[ $fingerprint == - ]] || fail conflict
    fi
}
report_profile() {
    read_profile
    printf 'AG_RESULT %s %s\n' "$secret" "$fingerprint"
}

if [[ -e $root || -L $root || -e $unit_file || -L $unit_file || -e $unit_link || -L $unit_link ]]; then
    [[ -d $root && ! -L $root && $(stat -c '%u:%a' -- "$root") == 0:755 ]] || fail conflict
    for file in "${tracked[@]}"; do owned_file "$file" || fail conflict; done
    private_files=(credential "$config")
    if [[ $kind == hysteria ]]; then private_files+=(server.key); fi
    for file in "${private_files[@]}"; do
        case $(stat -c '%a' -- "$root/$file") in
            400|600) ;;
            *) fail conflict ;;
        esac
    done
    if [[ -e $unit_link || -L $unit_link ]]; then
        [[ -L $unit_link && $(readlink -- "$unit_link") == "$unit_file" ]] || fail conflict
    fi
    shopt -s dotglob
    for file in "$root"/*; do
        [[ $file == "$manifest" ]] && continue
        allowed=0
        for path in "${tracked[@]}"; do
            if [[ $file == "$path" ]]; then allowed=1; break; fi
        done
        (( allowed )) || fail conflict
    done
    shopt -u dotglob
    read -r owner saved_kind saved_port < "$root/owner"
    [[ $saved_kind == "$kind" ]] || fail conflict
    [[ $saved_port == "$port" ]] || fail existing_port
    sha256sum "$unit_file" | cmp -s - "$root/unit.sha256" || fail conflict
    [[ $(systemctl show --property=FragmentPath --value "$unit") == "$unit_file" ]] || fail conflict
    dropins=$(systemctl show --property=DropInPaths --value "$unit") || fail conflict
    [[ -z $dropins ]] || fail conflict
    [[ -z $adopt || $owner == antigravity-proxy-v1 ]] || fail conflict
    if [[ $owner == antigravity-proxy-v1 ]]; then
        printf 'antigravity-proxy-v1 %s %s\n' "$kind" "$port" | cmp -s - "$root/owner" || fail conflict
        # Older installations have no trusted payload hashes. Only read an active profile.
        [[ ! -e $manifest && ! -L $manifest ]] || fail conflict
        read_profile
        write_config | cmp -s - "$root/$config" || fail conflict
        if [[ $kind == hysteria ]]; then
            cert=$(openssl x509 -in "$root/server.crt" -noout -fingerprint -sha256) || fail conflict
            [[ ${cert#*=} == "$fingerprint" ]] || fail conflict
        fi
        if [[ -z $adopt ]]; then
            systemctl is-active --quiet "$unit" && is_listening || fail legacy_service
            stage existing
            report_profile
            exit 0
        fi
        # Explicit local administrator action only. See docs/legacy-vps.md.
        if [[ $kind == hysteria ]]; then
            grep -Fxq 'Environment=HYSTERIA_DISABLE_UPDATE_CHECK=true' "$unit_file" || fail conflict
        fi
        printf 'antigravity-proxy-v2 %s %s\n' "$kind" "$port" > "$root/owner"
        (set -o noclobber; sha256sum "${tracked[@]}" > "$manifest") || fail conflict
    fi
    [[ $(<"$root/owner") == "antigravity-proxy-v2 $kind $port" ]] || fail conflict
    owned_file "$manifest" || fail conflict
    sha256sum "${tracked[@]}" | cmp -s - "$manifest" || fail conflict
    stage existing
    if [[ -n $adopt ]]; then
        printf 'Migration complete. Service state unchanged.\n'
        exit 0
    fi
    if ! systemctl is-active --quiet "$unit"; then
        assert_port_free
        systemctl start "$unit" >/dev/null 2>&1 || fail start
    fi
    wait_for_listener
    report_profile
    exit 0
fi
[[ -z $adopt ]] || fail conflict
[[ $(systemctl show --property=LoadState --value "$unit" 2>/dev/null || true) == not-found ]] || fail conflict
assert_port_free

work=$(mktemp -d /opt/.antigravity-proxy.XXXXXXXX)
created_dir=0
created_unit=0
committed=0
cleanup() {
    if (( !committed )); then
        if (( created_unit )); then
            systemctl disable --now "$unit" >/dev/null 2>&1 || true
            rm -f -- "$unit_file"
            systemctl daemon-reload >/dev/null 2>&1 || true
        fi
        if (( created_dir )); then
            rm -f -- "$root"/{proxy,server.json,server.yaml,server.crt,server.key,owner,credential,fingerprint,unit.sha256,manifest.sha256}
            rmdir -- "$root" || true
        fi
    fi
    rm -f -- "$work/asset"
    rmdir -- "$work" || true
}
trap cleanup EXIT
trap 'fail interrupted' HUP INT TERM

stage download
curl --disable --fail --silent --location --proto '=https' --proto-redir '=https'     --connect-timeout 8 --max-time 100 --output "$work/asset" "$source" || fail download
printf '%s  %s\n' "$checksum" "$work/asset" | sha256sum --status --check - || fail checksum

stage configure
assert_port_free
mkdir -m 0755 -- "$root" || fail conflict
created_dir=1
if [[ $kind == shadowsocks ]]; then
    archive_member=$(tar -tJf "$work/asset" | grep -Ex '(\./)?ssserver') || fail archive
    [[ $archive_member == ssserver || $archive_member == ./ssserver ]] || fail archive
    tar -xJOf "$work/asset" "$archive_member" > "$root/proxy" || fail archive
    secret=$(openssl rand -base64 16) || fail configure
    fingerprint=-
    write_config > "$root/$config"
    command_line="$root/proxy -c \${CREDENTIALS_DIRECTORY}/$config"
    tls_credentials=
else
    install -m 0755 "$work/asset" "$root/proxy"
    secret=$(openssl rand -base64 24) || fail configure
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve \
        -sha256 -nodes -days 3650 -subj '/CN=Antigravity Proxy VPS' -keyout "$root/server.key" -out "$root/server.crt" >/dev/null 2>&1 || fail certificate
    fingerprint=$(openssl x509 -in "$root/server.crt" -noout -fingerprint -sha256) || fail certificate
    fingerprint=${fingerprint#*=}
    write_config > "$root/$config"
    command_line="$root/proxy server -c \${CREDENTIALS_DIRECTORY}/$config"
    tls_credentials="Environment=HYSTERIA_DISABLE_UPDATE_CHECK=true
LoadCredential=server.crt:$root/server.crt
LoadCredential=server.key:$root/server.key"
fi
chmod 0755 "$root/proxy"
printf 'antigravity-proxy-v2 %s %s\n' "$kind" "$port" > "$root/owner"
printf '%s\n' "$secret" > "$root/credential"
printf '%s\n' "$fingerprint" > "$root/fingerprint"

stage start
[[ ! -L $unit_file ]] && (set -o noclobber; : > "$unit_file") || fail conflict
created_unit=1
cat > "$unit_file" <<EOF
[Unit]
Description=Antigravity Proxy ($kind)
After=network.target

[Service]
Type=simple
DynamicUser=yes
LoadCredential=$config:$root/$config
$tls_credentials
ExecStart=$command_line
Restart=on-failure
RestartSec=2
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
LimitCORE=0
StandardOutput=null
StandardError=null

[Install]
WantedBy=multi-user.target
EOF
chmod 0644 "$unit_file"
sha256sum "$unit_file" > "$root/unit.sha256"
sha256sum "${tracked[@]}" > "$manifest"
systemctl daemon-reload >/dev/null 2>&1 || fail start
[[ -z $(systemctl show --property=DropInPaths --value "$unit") ]] || fail conflict
systemctl enable --now "$unit" >/dev/null 2>&1 || fail start
wait_for_listener
committed=1
report_profile
