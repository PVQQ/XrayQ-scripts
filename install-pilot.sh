#!/usr/bin/env bash
# Independent first install only. Does not replace, start or stop any existing node.
set -euo pipefail
umask 077
app=/opt/xrayq-pilot
conf=/etc/xrayq-pilot
state=/var/lib/xrayq-pilot
unit=/etc/systemd/system/xrayq-pilot.service
account=xrayq-pilot
fail() { printf '%s\n' "$*" >&2; exit 1; }
[[ $EUID == 0 && $(uname -s) == Linux ]] || fail '需要 Linux 和 root'
owner=PVQQ
if [[ ${1:-} == --owner ]]; then
    [[ ${2:-} =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,37}[a-zA-Z0-9])?$ ]] || fail '请用 --owner 指定可信的 GitHub 组织名或用户名'
    owner=$2
    shift 2
fi
port=${1:-}
[[ $# == 1 && $port =~ ^[1-9][0-9]{3,4}$ ]] && (( port >= 1024 && port <= 65535 )) ||
    fail '用法 sudo bash install-pilot.sh [--owner OWNER] 新节点的独立 TCP 端口（1024–65535）'
for tool in curl unzip sha256sum ss awk systemctl useradd getent flock; do
    command -v "$tool" >/dev/null || fail "缺少 $tool"
done
version=$(systemctl --version | awk 'NR == 1 {print $2}')
[[ $version =~ ^[0-9]+$ ]] && (( version >= 249 )) || fail '需要 systemd 249 或更新版本，以支持端口限制'
mkdir -p /run/lock
exec 9>/run/lock/xrayq-pilot.lock
flock -n 9 || fail '正在安装试点服务'
for path in "$app" "$conf" "$unit" "$state"; do
    [[ ! -e $path && ! -L $path ]] || fail "已存在 $path，拒绝覆盖"
done
if systemctl cat xrayq-pilot.service >/dev/null 2>&1; then fail '试点服务已存在'; fi
if getent passwd "$account" >/dev/null || getent group "$account" >/dev/null; then
    fail '专用用户名或组已被使用，拒绝复用'
fi
listeners=$(ss -H -ltn "sport = :$port")
[[ -z $listeners ]] || fail '该 TCP 端口已被占用，请选择另一个端口'

case $(uname -m) in
    x86_64|amd64) arch=64 ;;
    arm64|aarch64) arch=arm64-v8a ;;
    s390x) arch=s390x ;;
    *) fail '试点包暂不支持该架构' ;;
esac
tmp=$(mktemp -d)
added=0
made_app=0
made_conf=0
made_unit=0
finish() {
    local status=$?
    set +e
    if (( status != 0 )); then
        if (( made_unit )); then rm -f -- "$unit"; systemctl daemon-reload; fi
        if (( made_conf )); then rm -rf -- "$conf"; fi
        if (( made_app )); then rm -rf -- "$app"; fi
        if (( added )); then userdel "$account"; fi
    fi
    rm -rf -- "$tmp"
    exit "$status"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
archive="XrayQ-linux-$arch.zip"
url="https://github.com/$owner/XrayQ/releases/latest/download/$archive"
fetch() {
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 --max-time 300 -o "$2" "$1"
}
fetch "$url.sha256" "$tmp/checksum"
[[ $(awk 'END{print NR}' "$tmp/checksum") == 1 ]] || fail '校验文件格式无效'
read -r hash name < "$tmp/checksum"
[[ $hash =~ ^[[:xdigit:]]{64}$ && $name == "$archive" ]] || fail '校验文件格式无效'
fetch "$url" "$tmp/release.zip"
(cd "$tmp" && printf '%s  release.zip\n' "$hash" | sha256sum -c -)
files=(config.yml dns.json route.json custom_inbound.json custom_outbound.json rulelist geoip.dat geosite.dat)
unzip -q "$tmp/release.zip" xrayq "${files[@]}" -d "$tmp/pkg"
# The main service's Geo timer does not run in an isolated pilot.
awk '/^GeoUpdate:/ {skip=1; next} /^[^[:space:]]/ {skip=0} !skip' "$tmp/pkg/config.yml" >"$tmp/pilot.yml"
sed "s|/etc/XrayQ/|$conf/|g" "$tmp/pilot.yml" >"$tmp/pkg/config.yml"
# Even if the administrator edits only ApiHost and ApiKey, never use example NodeID 1.
sed -i 's/^      NodeID: 1$/      NodeID: 0/' "$tmp/pkg/config.yml"
sed -i 's/^      RequireREALITY: false/      RequireREALITY: true/' "$tmp/pkg/config.yml"
grep -q '^      RequireREALITY: true ' "$tmp/pkg/config.yml"
grep -q '^      NodeID: 0$' "$tmp/pkg/config.yml"
cat > "$tmp/pilot.service" <<EOF
[Unit]
Description=XrayQ isolated REALITY pilot (TCP $port)
Wants=network-online.target
After=network-online.target

[Service]
User=$account
Group=$account
WorkingDirectory=$app
StateDirectory=xrayq-pilot
StateDirectoryMode=0700
Environment=XDG_STATE_HOME=$state
ExecStartPre=$app/xrayq check -c $conf/config.yml
ExecStart=$app/xrayq -c $conf/config.yml
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
UMask=0077
CapabilityBoundingSet=
SocketBindAllow=tcp:$port
SocketBindDeny=any
LimitNOFILE=65536
Restart=on-failure
RestartSec=15s

[Install]
WantedBy=multi-user.target
EOF
useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$account"
added=1
mkdir -m 755 "$app"
made_app=1
mkdir -m 750 "$conf"
made_conf=1
chgrp "$account" "$conf"
install -m 755 "$tmp/pkg/xrayq" "$app/xrayq"
for f in "${files[@]}"; do install -m 640 -g "$account" "$tmp/pkg/$f" "$conf/$f"; done
# Never overwrite another unit, even if it appeared during the download.
(set -o noclobber; cat "$tmp/pilot.service" > "$unit")
made_unit=1
chmod 644 "$unit"
systemctl daemon-reload
printf '仅已安装 xrayq-pilot.service，没有启动。面板新节点的服务端口必须是 %s。\n' "$port"
printf '将新配置写入 %s，填写新节点 ID，运行 %s/xrayq check -c %s/config.yml。\n' "$conf" "$app" "$conf"
printf '核对 REALITY 和端口后手工执行 systemctl start xrayq-pilot.service。\n'
