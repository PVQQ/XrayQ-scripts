#!/usr/bin/env bash
# Offline integration test: all file writes and systemd calls stay in the fixture.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(mktemp -d)
trap 'if [[ -n ${peer:-} ]]; then kill "$peer" 2>/dev/null || :; fi; rm -rf "$root"' EXIT
peer=''
export root
# Synthetic package only. Real tags are read from the verified installation.
export fixture_version=0.0.0
mkdir -p "$root"/{fixture,usr/bin,etc/systemd/system,bin}
export PATH="$root/bin:$PATH"
for script in xrayq.sh install.sh; do
    sed -e 's/\$EUID/0/g' -e "s|/usr/|$root/usr/|g; s|/etc/|$root/etc/|g; s|/run/lock|$root/lock|g" \
        "$script" > "$root/fixture/$script"
done
sed "s|/usr/|$root/usr/|g; s|/etc/|$root/etc/|g" xrayq.service > "$root/fixture/xrayq.service"
cat > "$root/bin/curl" <<'EOF'
#!/usr/bin/env bash
set -eu
while [[ $1 != -o ]]; do shift; done
url=$3
if [[ $url == */releases/latest ]]; then
    if [[ -e $root/no-lookup ]]; then exit 28; fi
    echo "${url%/latest}/tag/v9.8.7"
    exit
fi
echo "$url" >> "$root/urls"
case "$url" in
    https://api.github.com/repos/test-org/XrayQ/releases\?per_page=100) cp "$root/releases" "$2"; exit ;;
    https://github.com/test-org/XrayQ/releases/download/v1.1.0-multi.10/*) cp "$root/multi/${url##*/}" "$2"; exit ;;
    https://raw.githubusercontent.com/test-org/XrayQ-scripts/main/*) ;;
    https://github.com/test-org/XrayQ/releases/latest/download/*|https://github.com/PVQQ/XrayQ/releases/latest/download/*) ;;
    https://github.com/test-org/XrayQ/releases/download/v"$fixture_version"/*) ;;
    *) exit 22 ;;
esac
[[ $url != *"${FAIL_DOWNLOAD:-missing}" ]] || exit 22
cp "$root/fixture/${url##*/}" "$2"
EOF
cat > "$root/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$root/systemctl.log"
case $1 in
  show)
    if [[ -e $root/fail-show ]]; then exit 1; fi
    case $3 in
      ActiveState) if [[ -e $root/active ]]; then echo active; else echo inactive; fi ;;
      MainPID) echo "${peer:-123}" ;;
      *) exit 2 ;;
    esac ;;
  is-active) if [[ $3 == xrayq-geo.timer ]]; then test -e "$root/timer"; else test -f "$root/active"; fi ;;
  is-enabled) test -e "$root/timer" ;;
  start) [[ $2 == xrayq-geo-sync.path ]] ;;
  restart)
    if [[ $2 == xrayq-geo.timer ]]; then touch "$root/timer"; exit 0; fi
    if [[ -f "$root/fail-once" ]]; then
        rm -f "$root/fail-once" "$root/active"
    else
        touch "$root/active"
    fi ;;
  disable) if [[ $3 == xrayq-geo.timer ]]; then rm -f "$root/timer"; fi ;;
  enable) exit 0 ;;
  daemon-reload) test ! -e "$root/fail-reload" ;;
  *) exit 1 ;;
esac
EOF
printf '#!/bin/sh\nexit 0\n' > "$root/bin/sleep"
chmod +x "$root"/bin/*
archive=XrayQ-linux-64.zip
if [[ -n ${1:-} ]]; then
    # The real binary verifies the local peer PID before probing a live service.
    python3 - <<'PEER' &
import os,socket
with socket.socket(socket.AF_UNIX) as server:
    server.bind('\0xrayq-geo-v1-'+str(os.getpid()))
    server.listen()
    while True:
        with server.accept()[0] as conn:
            req=conn.recv(129,socket.MSG_WAITALL)
            assert len(req)==129 and req[:1]==b'?'
            conn.sendall(b'ok\n')
PEER
    export peer=$!
    cp "$1/$archive" "$1/$archive.sha256" "$root/fixture/"
else
    mkdir "$root/pkg"
    (cd "$root/pkg"
     cat > xrayq <<'EOF'
#!/bin/sh
case $1 in
  reload-geo)
    if [ -e "$root/delayed-failure" ]; then
        rm -f "$root/active" "$root/delayed-failure"
        exit 1
    fi
    echo --probe ;;
  geo-plan) if grep -q 'Enabled: false' "$3"; then echo disabled; else echo 'Sun *-*-* 09:55:00 UTC'; fi ;;
  *) echo "XrayQ $fixture_version Xray-core fixture" ;;
esac
EOF
     printf 'GeoUpdate:\n  Enabled: true\n' >config.yml
     touch config.yml dns.json route.json custom_inbound.json custom_outbound.json rulelist geoip.dat geosite.dat
     zip -q "$root/fixture/$archive" ./*)
    (cd "$root/fixture" && sha256sum "$archive" > "$archive.sha256")
fi
printf '#!/bin/sh\necho x86_64\n' > "$root/bin/uname"
sed -i 's/echo x86_64/if [ "$1" = -s ]; then echo Linux; else echo x86_64; fi/' "$root/bin/uname"
chmod +x "$root/bin/uname"
installer=$root/fixture/install.sh
bin=$root/usr/local/XrayQ/xrayq
menu=$root/usr/bin/xrayq
conf=$root/etc/XrayQ/config.yml
unzip -p "$root/fixture/$archive" config.yml > "$root/template"
if [[ ${IMPORT_FIXTURE:-0} == 1 ]]; then
    old="$root/old-node"
    mkdir -p "$old/cert"
    echo test >"$old/cert/file"
    printf 'UnknownInvalid: true\n' >"$old/config.yml"
    if bash "$installer" --owner test-org --import-only "$old"; then exit 1; fi
    [[ ! -e $bin && ! -e $conf ]]
    cat > "$old/config.yml" <<EOF
OutboundConfigPath: "$old/custom_outbound.json"
Nodes:
  - PanelType: Xboard
    ApiConfig:
      ApiHost: https://panel.invalid
      ApiKey: test-token
      NodeID: 2
      NodeType: Vless
    ControllerConfig:
      Sniffing:
        RouteOnly: false
        DestOverride: [tls]
  - PanelType: Xboard
    ApiConfig:
      ApiHost: https://panel.invalid
      ApiKey: test-token
      NodeID: 3
      NodeType: Vless
  - PanelType: Xboard
    ApiConfig: {ApiHost: "https://panel.invalid", ApiKey: test-token, NodeID: 4, NodeType: Vless}
    ControllerConfig:
      RealityFallbackSpeedLimit: 0
  - PanelType: Xboard
    ApiConfig: {ApiHost: "https://panel.invalid", ApiKey: test-token, NodeID: 5, NodeType: Vless}
    ControllerConfig:
      RealityFallbackSpeedLimit: 256
EOF
    echo '[]' > "$old/custom_outbound.json"
    cp "$old/config.yml" "$root/keep"
    ln -s "$old/config.yml" "$old/link"
    if bash "$installer" --owner test-org --import-only "$old"; then exit 1; fi
    rm "$old/link"
    sed 's|^OutboundConfigPath: .*|OutboundConfigPath: custom_outbound.json|' "$root/keep" >"$old/config.yml"
    if bash "$installer" --owner test-org --import-only "$old"; then exit 1; fi
    [[ ! -e $root/usr/local/XrayQ ]]
    sed 's/^OutboundConfigPath:/outboundconfigpath:/' "$root/keep" >"$old/config.yml"
    cp "$old/config.yml" "$root/keep"
    touch "$root/fail-reload"
    if bash "$installer" --owner test-org --import-only "$old"; then exit 1; fi
    [[ ! -e $root/usr/local/XrayQ && ! -e $conf ]]
    rm "$root/fail-reload"
    : > "$root/urls"
    bash "$installer" --owner test-org --import-only "$old"
    grep -q '/latest/download/XrayQ-linux-64.zip$' "$root/urls"
    cmp "$old/config.yml" "$root/keep"
    grep -Fq 'RouteOnly: false' "$conf"
    grep -Fq 'DestOverride: [tls]' "$conf"
    [[ $(grep -Ec 'RealityFallbackSpeedLimit: 100( #.*)?$' "$conf") == 2 ]]
    [[ $(grep -Ec 'RealityFallbackSpeedLimit: 0( #.*)?$' "$conf") == 1 ]]
    [[ $(grep -Ec 'RealityFallbackSpeedLimit: 256( #.*)?$' "$conf") == 1 ]]
    grep -Fq "$root/etc/XrayQ/custom_outbound.json" "$conf"
    cmp "$old/cert/file" "$root/etc/XrayQ/cert/file"
    [[ $(stat -c %a "$conf") == 600 ]]
    if bash "$installer" --owner test-org --import-only "$old"; then exit 1; fi
    if grep -Eq '^(enable|start|restart|stop|disable) ' "$root/systemctl.log"; then exit 1; fi
    "$bin" check -c "$conf"
    echo 'PASS: path migration, rejected links, no overwrite, preflight, no service changes'
    exit 0
fi
for bad in '' ../other owner/repo 'a b' -foo foo-; do
    if bash "$installer" --owner "$bad"; then exit 1; fi
done
[[ ! -e "$root/urls" ]]
if FAIL_DOWNLOAD=.zip bash "$installer"; then exit 1; fi
grep -Fxq "https://github.com/PVQQ/XrayQ/releases/latest/download/$archive.sha256" "$root/urls"
[[ ! -e "$bin" ]]
bash "$installer" --owner test-org
origin=$root/usr/local/XrayQ/repository-owner
[[ $(cat "$origin") == test-org ]]
printf '../other\n' > "$origin"
count=$(wc -l <"$root/urls")
if "$menu" update_shell; then exit 1; fi
if bash "$installer"; then exit 1; fi
[[ $(wc -l <"$root/urls") == "$count" ]]
echo test-org > "$origin"
grep -Fq "/latest/download/$archive" "$root/urls"
cmp "$root/template" "$conf"
[[ -x $bin && -x $menu && -L $root/usr/bin/XrayQ && ! -f $root/active ]]
if grep -q '^GeoUpdate:' "$root/template"; then
    [[ -f $root/timer && -f $root/etc/systemd/system/xrayq-geo-sync.path ]]
    sed -i 's/Enabled: true/Enabled: false/' "$conf"
    cp "$conf" "$root/disabled"
    bash "$installer" --latest
    cmp "$conf" "$root/disabled"
    [[ ! -e $root/timer ]]
    : > "$root/systemctl.log"
else
    [[ ! -e $root/timer && ! -e $root/etc/systemd/system/xrayq-geo-sync.path ]]
fi
cat > "$conf" <<EOF
# keep
OutboundConfigPath: $root/etc/XrayQ/custom_outbound.json
Nodes:
  - PanelType: Xboard
    ApiConfig:
      ApiHost: https://panel.invalid
      ApiKey: test-token
      NodeID: 1
      NodeType: Vless
EOF
cp "$conf" "$root/keep"
echo '[]' > "$root/etc/XrayQ/custom_outbound.json"
if [[ -n ${1:-} ]]; then
    cat >> "$conf" <<'EOF'
    ControllerConfig:
      Sniffing: {RouteOnly: true}
  - PanelType: Xboard
    ApiConfig: {ApiHost: "https://panel.invalid", ApiKey: test-token, NodeID: 2, NodeType: Vless}
    ControllerConfig: {RealityFallbackSpeedLimit: 0}
EOF
    chmod 640 "$conf"
    cp "$conf" "$root/keep"
    touch "$root/active"
    echo 'UnknownInvalid: true' >> "$conf"
    if bash "$installer"; then exit 1; fi
    if grep -Eq '^(stop|restart) xrayq$' "$root/systemctl.log"; then exit 1; fi
    cp "$root/keep" "$conf"
    rm "$root/active"
    bash "$installer" -latest
    [[ ! -f $root/active && $(stat -c %a "$conf") == 640 ]]
    cmp "$conf" "$root/keep"
    : > "$root/systemctl.log"
    echo 'PASS: preflight, omitted settings, explicit limits, sniffing, permissions and stopped service'
fi
echo oldgeo > "$root/etc/XrayQ/geoip.dat"
echo oldroutes > "$root/etc/XrayQ/route.json"
version=$("$bin" version)
fixture_version=$(awk '{print $2}' <<<"$version")
[[ $fixture_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
mv "$bin" "$root/installed"
echo old > "$bin"
touch "$root/active"
mv "$root/fixture/xrayq.sh" "$root/current-menu"
printf '#!/bin/sh\necho usage\nexit 0\n' > "$root/fixture/xrayq.sh"
if bash "$installer"; then exit 1; fi
[[ $(cat "$bin") == old && -f $root/active ]]
mv "$root/current-menu" "$root/fixture/xrayq.sh"
if FAIL_DOWNLOAD=.zip bash "$installer"; then exit 1; fi
[[ $(cat "$bin") == old ]]
cp "$root/fixture/$archive.sha256" "$root/good"
sed -i 's/^[a-z0-9]\{64\}/0000000000000000000000000000000000000000000000000000000000000000/' "$root/fixture/$archive.sha256"
if bash "$installer"; then exit 1; fi
mv "$root/good" "$root/fixture/$archive.sha256"
[[ $(cat "$bin") == old ]]
if bash "$installer" '../bad'; then exit 1; fi
if FAIL_DOWNLOAD=install.sh "$menu" update; then exit 1; fi
if FAIL_DOWNLOAD=xrayq.sh "$menu" update_shell; then exit 1; fi
cmp "$root/fixture/xrayq.sh" "$menu"
if [[ -n ${1:-} ]]; then
    echo '[{"tag":"out","protocol":"freedom","streamSettings":{"tlsSettings":{"pinnedPeerCertSha256":"test-pin"}}}]' > "$root/etc/XrayQ/custom_outbound.json"
    if bash "$installer" "$fixture_version" > "$root/guard.log" 2>&1; then exit 1; fi
    grep -q 'GO-2026-6651' "$root/guard.log"
    [[ $(cat "$bin") == old && -f $root/active ]]
    if grep -q '^restart ' "$root/systemctl.log"; then exit 1; fi
    echo '[]' > "$root/etc/XrayQ/custom_outbound.json"
fi
touch "$root/fail-show"
if bash "$installer"; then exit 1; fi
rm "$root/fail-show"
[[ $(cat "$bin") == old && -f $root/active ]]
touch "$root/fail-once"
if bash "$installer" "$fixture_version"; then exit 1; fi
[[ $(cat "$bin") == old && -f $root/active ]]
cmp "$conf" "$root/keep"
if [[ -z ${1:-} ]]; then
    touch "$root/delayed-failure"
    if bash "$installer"; then exit 1; fi
    [[ $(cat "$bin") == old && -f $root/active && ! -e $root/delayed-failure ]]
fi
"$menu" update "v$fixture_version"
start=$(wc -l <"$root/urls")
printf '2\n\n' | "$menu" >/dev/null
[[ $(wc -l <"$root/urls") == "$start" ]]
printf '2\ny\n' | "$menu" >/dev/null
tail -n "+$((start+1))" "$root/urls" | grep -F "/latest/download/$archive" >/dev/null
start=$(wc -l <"$root/urls")
"$menu" update
tail -n "+$((start+1))" "$root/urls" | grep -F "/latest/download/$archive" >/dev/null
"$menu" update_shell
if grep -q '^GeoUpdate:' "$root/template"; then
    [[ -f $root/timer ]] # An upgraded config without GeoUpdate uses the default.
    printf '\nGeoUpdate:\n  Enabled: false\n' >>"$conf"
    cp "$conf" "$root/keep"
    "$menu" update
    [[ ! -e $root/timer ]]
fi
"$bin" version | grep -F "XrayQ $fixture_version "
cmp "$conf" "$root/keep"
[[ -f $root/active ]]
grep -Fq "/download/v$fixture_version/XrayQ-linux-64.zip" "$root/urls"
grep -q '/latest/download/XrayQ-linux-64.zip$' "$root/urls"
[[ $(cat "$root/etc/XrayQ/geoip.dat") == oldgeo && $(cat "$root/etc/XrayQ/route.json") == oldroutes ]]
# Versions are shown, and a failed lookup does not matter.
"$menu" version > "$root/out"
grep -Fxq '最新正式版：v9.8.7' "$root/out"
bash "$installer" --owner test-org > "$root/out"
grep -q "正在下载 XrayQ 最新正式版 v9.8.7 (64)，当前版本 v$fixture_version" "$root/out"
grep -q '版本没有变化' "$root/out"
touch "$root/no-lookup"
bash "$installer" --owner test-org > "$root/out"
grep -q '正在下载 XrayQ 最新正式版 (64)' "$root/out"
rm "$root/no-lookup"
"$menu" <<< $'2\nn' > "$root/out" 2>&1 || :
grep -q "当前版本: .*v$fixture_version" "$root/out"
grep -Fq "当前版本：v$fixture_version，最新正式版：v9.8.7" "$root/out"
# Exercise the plain xrayq entry point, return to the menu and cancel migration.
"$menu" <<< $'25\n\n21\nn\nq' > "$root/menu-out" 2>&1
grep -Fq '18. 补齐配置' "$root/menu-out"
grep -Fq '19. 管理规则库' "$root/menu-out"
grep -Fq 'xrayq wait_ready' "$root/menu-out"
[[ $(grep -Fc '25. 查看命令行帮助' "$root/menu-out") == 2 ]]
! grep -Fq '[1/5]' "$root/menu-out"
echo 'PASS: install, version selection, downloads, checksums, rollback, update, self-update'
# A separate package with a fixed version proves that updates follow the
# installed binary and that a failed restart restores the previous channel.
if [[ -z ${1:-} ]]; then
    mkdir "$root/multi"
    cat > "$root/releases" <<'JSON'
[{"tag_name":"v9.0.0","draft":false,"prerelease":false},
 {"tag_name":"v1.1.0-multi.11","draft":true,"prerelease":true},
 {"tag_name":"v1.1.0-multi.12","draft":false,"prerelease":false},
 {"tag_name":"v1.1.0-multi.10","draft":false,"prerelease":true},
 {"tag_name":"v1.1.0-multi.9","draft":false,"prerelease":true}]
JSON
    sed -i 's/\$fixture_version/1.1.0-multi.10/g; /case \$1 in/a\  check) test ! -f "$root/reject" ;;' "$root/pkg/xrayq"
    (cd "$root/pkg" && zip -q "$root/multi/$archive" ./*)
    (cd "$root/multi" && sha256sum "$archive" > "$archive.sha256")
    side=${conf%/*}/multi-sni.yml
    if "$menu" switch other; then exit 1; fi
    touch "$root/reject"
    if "$menu" switch multi; then exit 1; fi
    rm "$root/reject"
    [[ ! -e $side && -f $root/active ]]
    touch "$root/fail-once"
    if "$menu" switch multi; then exit 1; fi
    [[ ! -e $side && -f $root/active ]]
    "$bin" version | grep -F "XrayQ $fixture_version "
    "$menu" switch multi
    "$menu" version > "$root/show"
    grep -Fxq '更新通道: multi' "$root/show"
    [[ $(stat -c %a "$side") == 600 ]]
    echo '1: [www.example.org]' > "$side"
    cp "$side" "$root/saved"
    "$menu" update
    "$bin" version | grep -F 'XrayQ 1.1.0-multi.10 '
    echo '[]' > "$root/releases"
    if "$menu" update; then exit 1; fi
    "$bin" version | grep -F 'XrayQ 1.1.0-multi.10 '
    touch "$root/delayed-failure"
    if "$menu" switch main; then exit 1; fi
    "$bin" version | grep -F 'XrayQ 1.1.0-multi.10 '
    [[ -f $root/active ]]
    "$menu" <<< $'26\n1\ny\n\nq' > "$root/switch"
    "$bin" version | grep -F "XrayQ $fixture_version "
    rm "$root/active"
    "$menu" update v1.1.0-multi.10
    "$bin" version | grep -F 'XrayQ 1.1.0-multi.10 '
    "$menu" switch main
    [[ ! -e $root/active ]]
    cmp "$side" "$root/saved"
    cmp "$conf" "$root/keep"
    echo 'PASS: channel filtering, switch, rollback, preservation and stopped service'
fi
