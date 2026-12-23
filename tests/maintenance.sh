#!/usr/bin/env bash
# No network, device registration, package installation or service access.
set -euo pipefail
cd "$(dirname "$0")/.."
# The Compose service has no systemd timer.
if grep -Eq '^GeoUpdate:' config/config.yml; then
    echo 'Keep systemd GeoUpdate out of the Compose template' >&2
    exit 1
fi
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
export root PATH="$root/bin:$PATH"
dir=$root/etc/XrayQ
menu=$root/menu
mkdir -p "$dir" "$root"/{bin,usr/local/XrayQ,source,etc/systemd/system}
sed -e 's/\$EUID/0/g' -e "s|/usr/|$root/usr/|g; s|/etc/|$root/etc/|g; s|/run/lock|$root/lock|g; s|/var/backups|$root/backups|g" \
    xrayq.sh > "$menu"
echo test-org > "$root/usr/local/XrayQ/repository-owner"
cat > "$root/bin/curl" <<'EOF'
#!/usr/bin/env bash
set -eu
while [[ $1 != -o ]]; do shift; done
[[ $3 == https://raw.githubusercontent.com/test-org/XrayQ/main/release/geodata/* ||
   $3 == https://github.com/MetaCubeX/meta-rules-dat/releases/latest/download/* ||
   $3 == https://mirror.example.org/data/* ]]
echo "${3##*/}" >> "$root/downloads"
if [[ $3 == */geoip.dat && -e $root/changing ]]; then
    sed -i 's/^./X/' "$root/source/geosite.dat.sha256sum"
fi
case $3 in
    https://mirror.example.org/data/custom-ip) cp "$root/source/geoip.dat" "$2" ;;
    https://mirror.example.org/data/custom-domain) cp "$root/source/geosite.dat" "$2" ;;
    https://mirror.example.org/data/ip.sha) sed 's/geoip.dat/custom-ip/' "$root/source/geoip.dat.sha256sum" > "$2" ;;
    https://mirror.example.org/data/domain.sha) cut -d' ' -f1 "$root/source/geosite.dat.sha256sum" > "$2" ;;
    *) cp "$root/source/${3##*/}" "$2" ;;
esac
EOF
cat > "$root/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$root/systemd.log"
case "$1" in
  is-enabled)
    if [[ $3 == xrayq-geo.timer && $# -gt 3 && -e $root/watch ]]; then exit 0; fi
    case ${!#} in
      xrayq.service|XrayR.service)
        [[ -e "$root/${!#}" ]] || exit 1
        if [[ $2 != --quiet ]]; then echo enabled; fi ;;
      *) test -e "$root/timer-enabled" ;;
    esac ;;
  enable)
    case $2 in
      xrayq.service|XrayR.service)
        if [[ -e $root/fail-$2 ]]; then exit 70; fi
        if [[ ! -e $root/no-link ]]; then touch "$root/$2"; fi ;;
      xrayq-geo.timer) touch "$root/timer-enabled" ;;
      xrayq-geo-sync.path) touch "$root/watch" ;;
    esac ;;
  disable)
    case ${!#} in
      xrayq.service|XrayR.service) rm -f "$root/${!#}" ;;
      xrayq-geo.timer) rm -f "$root/timer-enabled" "$root/timer-active" ;;
      xrayq-geo-sync.path) rm -f "$root/watch" ;;
    esac ;;
  start)
    case $2 in
      xrayq-geo-sync.path) ;;
      xrayq) [[ ! -e $root/fail-start ]] && touch "$root/active" ;;
      XrayR.service) touch "$root/old-active" ;;
      *) exit 2 ;;
    esac ;;
  stop)
    case $2 in
      xrayq) rm -f "$root/active" ;;
      XrayR.service) rm -f "$root/old-active" ;;
      *) exit 2 ;;
    esac ;;
  reset-failed) ;;
  is-active)
    case $3 in
      xrayq-geo.timer) test -e "$root/timer-active" ;;
      XrayR.service) test -e "$root/old-active" ;;
      *) test -e "$root/active" ;;
    esac ;;
  show)
    case "$3" in
      MainPID) echo 123 ;;
      LoadState) if [[ -e $root/old-unit ]]; then echo loaded;else echo not-found;fi ;;
      ActiveState)
        file=active
        if [[ ${!#} == XrayR.service ]]; then file=old-active; fi
        if [[ -e $root/$file ]]; then echo active;else echo inactive;fi ;;
      *) exit 2 ;;
    esac ;;
  daemon-reload|list-timers) exit 0 ;;
  restart) [[ $2 == xrayq-geo.timer ]] && touch "$root/timer-active" ;;
  *) exit 2 ;;
esac
EOF
cat > "$root/bin/crontab" <<'EOF'
#!/bin/bash
if [[ $1 == -l ]]; then cat "$root/cron";else [[ ! -e $root/fail-cron ]] && cp "$1" "$root/cron";fi
EOF
cat > "$root/bin/warp-cli" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$root/warp"
case "$*" in
  "registration show") test -e "$root/registered" ;;
  "registration new") touch "$root/registered" ;;
  "mode proxy") test ! -f "$root/mode-failure" ;;
esac
EOF
cat > "$root/usr/local/XrayQ/xrayq" <<'EOF'
#!/usr/bin/env bash
if [[ $1 == geo-plan ]];then
    echo "${CALENDAR:-Sun *-*-* 09:55:00 UTC}"
    if [[ -e $root/mirror ]];then
        u=https://mirror.example.org/data
        printf '%s\n' "$u/custom-ip" "$u/custom-domain" "$u/ip.sha" "$u/domain.sha"
        exit 0
    fi
    u=https://github.com/MetaCubeX/meta-rules-dat/releases/latest/download
    printf '%s\n' "$u/geoip.dat" "$u/geosite.dat" "$u/geoip.dat.sha256sum" "$u/geosite.dat.sha256sum"
    exit 0
fi
if [[ $1 == reload-geo ]]; then
    if [[ $2 == --help ]];then echo --probe; exit;fi
    [[ $4 == --pid && $5 == 123 ]] || exit 2
    if [[ ${6:-} == --probe ]]; then test ! -f "$root/no-probe";exit;fi
    if [[ -e $root/fail ]]; then rm "$root/fail";exit 1;fi
    cat "$root/etc/XrayQ/geoip.dat" >> "$root/loaded"
    exit 0
fi
[[ $1 == check && $2 == -c && $3 == "$root/etc/XrayQ/config.yml" ]] || exit 1
if [[ $# == 5 ]]; then
    [[ $PWD == "$root/usr/local/XrayQ" ]] || exit 1
    [[ $4 == --assets && -f $5/geoip.dat && -f $5/geosite.dat && ! -f $root/reject ]] || exit 1
fi
EOF
printf '#!/bin/sh\nexit 0\n' > "$root/bin/sleep"
chmod +x "$root"/bin/* "$menu" "$root/usr/local/XrayQ/xrayq"
for file in geoip.dat geosite.dat; do
    echo "old-$file" > "$dir/$file"
    echo "new-$file" > "$root/source/$file"
    gzip -n -c "$root/source/$file" > "$root/source/$file.gz"
done
check_pair() {
    for file in geoip.dat geosite.dat; do [[ $(cat "$dir/$file") == "$1-$file" ]]; done
}
sums() { (cd "$root/source"; sha256sum geoip.dat geosite.dat > SHA256SUMS; for f in geoip.dat geosite.dat;do sha256sum "$f" >"$f.sha256sum";done); }
"$menu" check
if "$menu" update_geo rollback; then exit 1; fi
sums
sed -i 's|geoip.dat|../geoip.dat|' "$root/source/SHA256SUMS"
if "$menu" update_geo snapshot; then exit 1; fi
sums
sed -i '1s/^./X/' "$root/source/SHA256SUMS"
if "$menu" update_geo snapshot; then exit 1; fi
sums
sed -i '1s/^[a-f0-9]\{64\}/0000000000000000000000000000000000000000000000000000000000000000/' "$root/source/SHA256SUMS"
if "$menu" update_geo snapshot; then exit 1; fi
sums
touch "$root/changing"
if "$menu" update_geo; then exit 1; fi
rm "$root/changing"
sums
sed -i 's/geosite.dat/geoip.dat/' "$root/source/geosite.dat.sha256sum"
if "$menu" update_geo; then exit 1; fi
sums
sed -i 's/^[a-f0-9]\{64\}/0000000000000000000000000000000000000000000000000000000000000000/' "$root/source/geoip.dat.sha256sum"
if "$menu" update_geo; then exit 1; fi
sums
touch "$root/reject"
if "$menu" update_geo; then exit 1; fi
rm "$root/reject"
check_pair old
"$menu" update_geo
check_pair new
[[ ! -e $root/loaded ]]
: > "$root/downloads"
"$menu" update_geo
[[ $(wc -l < "$root/downloads") == 2 ]]
touch "$root/active" "$root/no-probe"
if "$menu" update_geo rollback;then exit 1;fi
check_pair new
rm "$root/no-probe"
touch "$root/active" "$root/fail"
if "$menu" update_geo rollback; then exit 1; fi
check_pair new
[[ -e $root/active && ! -e $root/fail ]]
"$menu" update_geo rollback
check_pair old
"$menu" rollback_geo
check_pair new
[[ $(tail -1 "$root/loaded") == new-geoip.dat ]]
touch "$root/mirror"
for f in geoip.dat geosite.dat;do echo "mirror-$f" > "$root/source/$f";done
sums
"$menu" update_geo
check_pair mirror
grep -q '^custom-domain$' "$root/downloads"
grep -q '^ip.sha$' "$root/downloads"
rm "$root/mirror"
if grep -E '^(restart|stop|start) ' "$root/systemd.log";then exit 1;fi
"$menu" geo_weekly enable
base=$root/etc/systemd/system/xrayq-geo
grep -Fqx 'OnCalendar=Sun *-*-* 09:55:00 UTC' "$base.timer"
grep -Fqx "ExecStart=$root/usr/bin/xrayq update_geo scheduled" "$base.service"
grep -Fqx "PathChanged=$dir/config.yml" "$base-sync.path"
grep -Fqx "ExecStart=$root/usr/bin/xrayq geo_schedule sync" "$base-sync.service"
grep -Fqx 'enable xrayq-geo-sync.path xrayq-geo-sync.service' "$root/systemd.log"
mkdir -p "$root/usr/bin" "$root/runtime"
ln -s "$menu" "$root/usr/bin/xrayq"
XDG_RUNTIME_DIR="$root/runtime" systemd-analyze --user verify "$base"{.timer,.service,-sync.path,-sync.service}
[[ -f $root/timer-active && -f $root/timer-enabled ]]
"$menu" geo_schedule sync
[[ $(grep -c '^restart xrayq-geo.timer$' "$root/systemd.log") == 1 ]]
CALENDAR="*-*-* 03:14:00 America/New_York" "$menu" geo_schedule sync
grep -Fqx 'OnCalendar=*-*-* 03:14:00 America/New_York' "$root/etc/systemd/system/xrayq-geo.timer"
if CALENDAR="bad" "$menu" geo_schedule apply;then exit 1;fi
grep -Fqx 'OnCalendar=*-*-* 03:14:00 America/New_York' "$root/etc/systemd/system/xrayq-geo.timer"
CALENDAR=disabled "$menu" geo_schedule sync
[[ ! -f $root/timer-active && ! -f $root/timer-enabled ]]
: >"$root/downloads"
CALENDAR=disabled "$menu" update_geo scheduled
"$menu" update_geo scheduled  # The old queued time no longer matches.
[[ ! -s $root/downloads ]]
CALENDAR=disabled "$menu" update_geo
[[ -s $root/downloads ]]
"$menu" geo_schedule sync
[[ -f $root/timer-active && -f $root/timer-enabled ]]
: >"$root/downloads"
"$menu" update_geo scheduled
[[ -s $root/downloads ]]
"$menu" geo_schedule disable
[[ ! -f $root/timer-active && ! -f $root/timer-enabled ]]
echo 'custom' > "$base-sync.path"
if "$menu" geo_schedule apply; then exit 1; fi
grep -qx custom "$base-sync.path"
rm "$base-sync.path"
# --- one-step migration ---
printf '#!/bin/sh\nexit 0\n' > "$root/bin/journalctl"
# The management script shares the process name XrayR. Only a program counts.
/bin/sleep 600 &
export stray=$! shell=$$
trap 'kill $stray; rm -rf -- "$root"' EXIT
printf '#!/bin/sh\necho $shell\nif test -e "$root/stray"; then echo $stray; fi\n' > "$root/bin/pgrep"
chmod +x "$root/bin/journalctl" "$root/bin/pgrep"
unit=$root/etc/systemd/system/xrayq.service
echo 'Nodes:' > "$dir/config.yml"
if "$menu" migrate; then exit 1; fi # Nothing imported yet.
touch "$unit"
u=https://github.com/MetaCubeX/meta-rules-dat/releases/latest/download
d=$root/etc/XrayR
{
    echo 'PATH=/usr/local/XrayR:/usr/bin'
    echo '# 0 1 * * * XrayR restart'
    echo '10 3 * * * keep-this'
    echo "55 9 * * * rm -f $d/geoip.dat $d/geosite.dat && wget -c -q -P $d/ \"$u/geoip.dat\" && XrayR restart >> /root/georestart.log 2>&1"
    echo '0 4 * * 1 acme.sh --cron && systemctl restart XrayR'
} > "$root/cron"
cp "$root/cron" "$root/initial"
# State before a switch: XrayR runs and starts at boot, XrayQ does neither.
before() {
    rm -f "$root"/{active,xrayq.service}
    touch "$root"/{old-unit,old-active,XrayR.service}
    cp "$root/initial" "$root/cron"
    : > "$root/systemd.log"
}
unchanged() {
    [[ -e $root/old-active && -e $root/XrayR.service && ! -e $root/active && ! -e $root/xrayq.service ]]
    cmp "$root/initial" "$root/cron"
}
# Refusals that must never touch a service.
mv "$root/usr/local/XrayQ/xrayq" "$root/real"
printf '#!/bin/sh\necho bad-route >&2\nexit 1\n' > "$root/usr/local/XrayQ/xrayq"
chmod +x "$root/usr/local/XrayQ/xrayq"
before
if "$menu" migrate 2>"$root/err"; then exit 1; fi
grep -q bad-route "$root/err"
mv "$root/real" "$root/usr/local/XrayQ/xrayq"
unchanged
cat > "$dir/config.yml" <<'EOF'
Nodes:
  - PanelType: NewV2board
    ControllerConfig:
      EnableREALITY: true # local
      DisableLocalREALITYConfig: true
  - PanelType: NewV2board
    ControllerConfig:
      # EnableREALITY: true
      EnableREALITY: false
  - PanelType: NewV2board
    ControllerConfig:
      EnableREALITY: true
      DisableLocalREALITYConfig: false # true
EOF
if "$menu" migrate > "$root/out"; then exit 1; fi
grep -q '第 3 个节点' "$root/out"
unchanged
if grep -Eq '^(start|stop|enable|disable|restart) ' "$root/systemd.log"; then exit 1; fi
if "$menu" migrate --bad; then exit 1; fi
# Every later failure restores XrayR, its boot entry and the crontab.
for problem in fail-start no-probe stray fail-xrayq.service no-link fail-cron; do
    before
    touch "$root/$problem"
    if [[ $problem == no-link ]]; then rm "$root/XrayR.service"; fi # Not enabled before either.
    if XRAYQ_READY_TIMEOUT=3 "$menu" migrate --force; then exit 1; fi
    rm "$root/$problem"
    if [[ $problem == no-link ]]; then
        [[ ! -e $root/XrayR.service ]]
        touch "$root/XrayR.service"
    fi
    unchanged
    if [[ $problem == stray ]] && grep -Eq '^(start|stop) ' "$root/systemd.log"; then exit 1; fi
done
# XrayR cannot be enabled again: keep it running, and keep the new boot entry.
before
touch "$root/fail-cron" "$root/fail-XrayR.service"
if "$menu" migrate --force; then exit 1; fi
rm "$root/fail-cron" "$root/fail-XrayR.service"
[[ -e $root/old-active && -e $root/xrayq.service && ! -e $root/active ]]
# Success from the usual state, and when both were started by hand.
for both in 0 1; do
    before
    rm -rf "$root/backups"
    if (( both )); then touch "$root/active"; fi
    "$menu" migrate --force > "$root/out"
    [[ -e $root/active && -e $root/xrayq.service && ! -e $root/old-active && ! -e $root/XrayR.service ]]
    [[ $(grep -c '^start xrayq$' "$root/systemd.log") == $((1 - both)) ]]
    cmp "$root/initial" "$root"/backups/xrayq-crontab.*
    [[ $(grep -c '^# XrayQ 迁移时停用: ' "$root/cron") == 2 ]]
    grep -Fxq 'PATH=/usr/local/XrayR:/usr/bin' "$root/cron"
    grep -Fxq '10 3 * * * keep-this' "$root/cron"
    [[ $(wc -l < "$root/cron") == $(wc -l < "$root/initial") ]]
    grep -q '其中 1 行看起来和证书有关' "$root/out"
    [[ -f $root/timer-active ]]
done
# Running it again changes nothing. The old command name still works.
cp "$root/cron" "$root/done"
"$menu" finish_migration
cmp "$root/done" "$root/cron"
[[ -e $root/active && $(ls "$root/backups" | wc -l) == 1 ]]
# A last crontab line without a newline is not a job of XrayR.
printf '10 3 * * * keep-this' > "$root/cron"
"$menu" migrate > "$root/out"
if grep -q '已注释' "$root/out"; then exit 1; fi
[[ $(cat "$root/cron") == '10 3 * * * keep-this' ]]
# No XrayR service and no crontab at all.
rm -f "$root"/{old-unit,active,xrayq.service}
: > "$root/cron"
"$menu" migrate --force
[[ -e $root/active && -e $root/xrayq.service && ! -s $root/cron ]]
CALENDAR=disabled "$menu" migrate --force
[[ ! -f $root/timer-active && ! -f $root/timer-enabled ]]
[[ ! -e $root/warp ]]
"$menu" warp register
"$menu" warp register
[[ $(grep -c '^registration new$' "$root/warp") == 1 ]]
touch "$root/mode-failure"
if "$menu" warp connect; then exit 1; fi
if grep -q '^connect$' "$root/warp"; then exit 1; fi
rm "$root/mode-failure"
"$menu" warp connect
diff -u <(printf '%s\n' 'mode proxy' 'proxy port 40000' connect status) <(tail -4 "$root/warp")
"$menu" warp disconnect
echo 'PASS: check, manifest, checksum, preflight, hot reload, weekly timer, migration, rollback, WARP proxy and registration guards'

# The CLI must not report success when systemd cannot perform the operation.
touch "$root/etc/systemd/system/xrayq.service"
printf '#!/bin/sh\nexit 71\n' > "$root/bin/systemctl"
for action in start stop restart enable disable status; do
    result=0
    "$menu" "$action" >"$root/result" 2>&1 || result=$?
    [[ $result == 71 ]] && ! grep -q '成功$' "$root/result" || exit 1
done
cat >"$root/bin/systemctl" <<'EOF'
#!/bin/bash
case $1 in
    is-active|stop) exit 0 ;;
    show)
        if [[ $3 == ActiveState ]]; then echo active
        elif [[ -e $root/different-pid ]]; then echo 124
        else echo 123; fi ;;
    *) exit 1 ;;
esac
EOF
if "$menu" stop;then exit 1;fi
"$menu" wait_ready
# A new PID between probe and acknowledgement cannot confirm the first one.
sed -i '/^if .*== reload-geo .*then$/a\    touch "$root/different-pid"' "$root/usr/local/XrayQ/xrayq"
if "$menu" wait_ready;then exit 1;fi
test -e "$root/different-pid"
echo 'PASS: systemd status, exit codes and readiness PID'
