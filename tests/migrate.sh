#!/usr/bin/env bash
# The complete --import-config flow with a synthetic package. Service state,
# the crontab and every path stay in the fixture.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
export root PATH="$root/bin:$PATH" XRAYQ_READY_TIMEOUT=3
mkdir -p "$root"/{bin,fixture,pkg,state,usr/bin,etc/systemd/system}
for script in xrayq.sh install.sh; do
    sed -e 's/\$EUID/0/g' -e "s|/usr/|$root/usr/|g; s|/etc/|$root/etc/|g; s|/run/lock|$root/lock|g; s|/var/backups|$root/backups|g; s|/root/|$root/root/|g" \
        "$script" > "$root/fixture/$script"
done
sed "s|/usr/|$root/usr/|g; s|/etc/|$root/etc/|g" xrayq.service > "$root/fixture/xrayq.service"
cat > "$root/bin/curl" <<'STUB'
#!/usr/bin/env bash
set -eu
while [[ $1 != -o ]]; do shift; done
cp "$root/fixture/${3##*/}" "$2"
STUB
# One file per fact: UNIT.active and UNIT.enabled. A unit with UNIT.loop keeps
# crashing: systemd starts it over and over, it is never active. sig-VERB-UNIT
# names a signal for the caller of that command.
cat > "$root/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
s=$root/state
echo "$*" >> "$root/systemctl.log"
last=${!#}; last=${last%.service}
if [[ -e $root/sig-$1-$last ]]; then kill -"$(cat "$root/sig-$1-$last")" $PPID; fi
case $1 in
  start) touch "$s/$last.active" ;;
  restart) touch "$s/$last.active" ;;
  stop) rm -f "$s/$last.active" ;;
  enable) for u in "${@:2}"; do touch "$s/${u%.service}.enabled"; done ;;
  disable) rm -f "$s/$last.enabled"; if [[ $2 == --now ]]; then rm -f "$s/$last.active"; fi ;;
  is-active) [[ -e $s/$last.active && ! -e $s/$last.loop ]] ;;
  is-enabled) if [[ -e $s/$last.enabled ]]; then [[ $2 == --quiet ]] || echo enabled; else [[ $2 == --quiet ]] || echo disabled; exit 1; fi ;;
  show)
    case $3 in
      LoadState) if [[ $last == XrayR ]]; then echo loaded; else echo not-found; fi ;;
      SubState) echo auto-restart ;;
      ActiveState) if [[ -e $s/$last.active && -e $s/$last.loop ]]; then echo activating; elif [[ -e $s/$last.active ]]; then echo active; else echo inactive; fi ;;
      MainPID) echo 321 ;;
    esac ;;
  daemon-reload|reset-failed|list-timers) ;;
  *) exit 2 ;;
esac
STUB
cat > "$root/bin/crontab" <<'STUB'
#!/bin/bash
if [[ $1 == -l ]]; then cat "$root/cron"; elif [[ -e $root/fail-cron ]]; then exit 1; else cp "$1" "$root/cron"; fi
if [[ $1 != -l && -e $root/sig-cron ]]; then kill -INT $PPID; fi
STUB
for name in sleep journalctl; do printf '#!/bin/sh\nexit 0\n' > "$root/bin/$name"; done
printf '#!/bin/sh\nexit 1\n' > "$root/bin/pgrep"
printf '#!/bin/sh\nif [ "$1" = -s ]; then echo Linux; else echo x86_64; fi\n' > "$root/bin/uname"
cat > "$root/pkg/xrayq" <<'STUB'
#!/usr/bin/env bash
case $1 in
  version) echo 'XrayQ 0.0.0 Xray-core fixture' ;;
  geo-plan) echo 'Sun *-*-* 09:55:00 UTC' ;;
  reload-geo) if [[ $2 == --help ]]; then echo --probe; else test ! -e "$root/not-ready"; fi ;;
  import-config)
    if [[ $2 == --help ]]; then
        echo --list-sniffing
        if [[ -n ${TEST_OVERRIDE:-} ]]; then echo 'route (http, tls, quic, route only), override (http, tls, quic, replace destination)'; fi
        if [[ -n ${TEST_ROUTE:-} ]]; then echo 'route (http, tls, quic, route only)'; fi
        exit 0
    fi
    if [[ $4 == --list-sniffing ]]; then
        if grep -q '^# sniffing' "$3"; then
            echo 'configured node 3'
        else
            if ! grep -q 'only-off' "$3"; then echo 'unset node 1'; fi
            if grep -q 'some-off\|only-off' "$3"; then echo 'disabled node 2'; fi
        fi
        exit
    fi
    cp "$3" "$5"
    if ! grep -q '^# sniffing' "$5"; then echo "# sniffing ${*: -5:1} ${*: -3:1} ${!#}" >> "$5"
    elif [[ ${!#} != keep ]]; then sed -i "s/^# sniffing.*/# sniffing changed ${!#}/" "$5"; fi
    grep -q '^GeoUpdate:' "$5" || printf 'GeoUpdate:\n  Enabled: true\n' >> "$5" ;;
  check)
    echo '[Warning] The feature X is deprecated'
    dir=$(dirname "$3")
    if grep -q missing-tag "$dir/route.json"; then echo "Error: unknown outboundTag in $dir/route.json" >&2; exit 1; fi ;;
esac
STUB
chmod +x "$root"/bin/* "$root/pkg/xrayq"
printf 'GeoUpdate:\n  Enabled: true\nNodes:\n  - ApiConfig:\n      ApiKey: "CHANGE_ME"\n' > "$root/pkg/config.yml"
(cd "$root/pkg"
 for f in dns.json route.json custom_inbound.json custom_outbound.json rulelist geoip.dat geosite.dat; do echo "packaged $f" > "$f"; done
 zip -q "$root/fixture/XrayQ-linux-64.zip" ./*)
(cd "$root/fixture" && sha256sum XrayQ-linux-64.zip > XrayQ-linux-64.zip.sha256)
installer=$root/fixture/install.sh
menu=$root/usr/bin/xrayq
conf=$root/etc/XrayQ
old=$root/etc/XrayR
state=$root/state
reset() {
    rm -rf "${root:?}"/{etc,usr,state,backups,root,not-ready,fail-cron,systemctl.log} "$root"/sig-*
    mkdir -p "$old" "$state" "$root/usr/bin" "$root/etc/systemd/system"
    touch "$state"/XrayR.{active,enabled}
    # The stock XrayR template mentions its own directory in comments.
    cat > "$old/config.yml" <<CONF
Log:
  AccessPath: # $old/access.Log
DnsConfigPath: # $old/dns.json # Path to dns config
RouteConfigPath: $old/route.json # Path to route config
# CertFile: $old/cert/a.crt
Nodes:
  - PanelType: NewV2board
    ApiConfig: {ApiKey: real-token}
CONF
    echo old-route > "$old/route.json"
    echo '55 9 * * * XrayR restart' > "$root/cron"
}
on_xrayr() { [[ -e $state/XrayR.active && -e $state/XrayR.enabled && ! -e $state/xrayq.active && ! -e $state/xrayq.enabled && $(cat "$root/cron") == '55 9 * * * XrayR restart' ]]; }
on_xrayq() { [[ ! -e $state/XrayR.active && ! -e $state/XrayR.enabled && -e $state/xrayq.active && -e $state/xrayq.enabled && $(cat "$root/cron") == '# XrayQ 迁移时停用: 55 9 * * * XrayR restart' ]]; }

# One command, from a running XrayR to a running XrayQ.
reset
bash "$installer" --import-config "$old" | tee "$root/out"
on_xrayq
grep -Fxq "RouteConfigPath: $conf/route.json # Path to route config" "$conf/config.yml"
grep -q '^GeoUpdate:' "$conf/config.yml"
[[ $(cat "$conf/route.json") == old-route && $(cat "$old/route.json") == old-route ]]
[[ -e $state/xrayq-geo.timer.enabled ]]
grep -q '有 1 条旧协议' "$root/out"
if grep -q 'is deprecated' "$root/out"; then exit 1; fi
# Repeating the command is harmless.
bash "$installer" --import-config "$old"
on_xrayq

# Without a terminal the old behaviour stays. A set variable answers for you.
grep -Fxq '# sniffing xrayr off keep' "$conf/config.yml"
for mode in web off; do
    reset
    XRAYQ_SNIFFING=$mode bash "$installer" --import-config "$old"
    grep -Fxq "# sniffing $mode off keep" "$conf/config.yml"
done
reset
if XRAYQ_SNIFFING=all bash "$installer" --import-config "$old"; then exit 1; fi
on_xrayr
[[ ! -e $conf ]]
# On a terminal, Enter keeps the marked choice and wrong input asks again.
# Nodes that turned sniffing off get their own question, and Enter keeps it off.
ask() { script -qec "bash $menu choose_sniffing $root/usr/local/XrayQ/xrayq $old/config.yml $1 note 2>/dev/null" /dev/null <<<"$2" | tr -d '\r' | grep -Eo '(override|route|xrayr|web|off) (override|route|xrayr|web|off) (keep|override|route|xrayr|web|off)$'; }
reset
bash "$installer" --import-only "$old"
[[ $(ask xrayr '') == 'xrayr off keep' && $(ask web '') == 'web off keep' && $(ask web 3) == 'off off keep' ]]
[[ $(ask web $'9\n4\n1') == 'xrayr off keep' ]] # 4 is not offered here.
export TEST_ROUTE=1
[[ $(ask web '') == 'route off keep' && $(ask xrayr 5) == 'route off keep' && $(ask web 2) == 'web off keep' ]]
unset TEST_ROUTE
echo '# some-off' >> "$old/config.yml"
[[ $(ask xrayr $'\n') == 'xrayr off keep' && $(ask xrayr $'2\n1') == 'web xrayr keep' && $(ask xrayr $'\nx\n2') == 'xrayr web keep' ]]
sed -i 's/some-off/only-off/' "$old/config.yml"
[[ $(ask xrayr '') == 'xrayr off keep' && $(ask xrayr 1) == 'xrayr xrayr keep' ]]
# A node with its own section is asked too, and Enter leaves it alone.
sed -i 's/only-off/sniffing own/' "$old/config.yml"
[[ $(ask xrayr '') == 'xrayr off keep' && $(ask xrayr 4) == 'xrayr off keep' && $(ask xrayr 3) == 'xrayr off off' ]]
export TEST_OVERRIDE=1
[[ $(ask web 1) == 'route off route' && $(ask web 2) == 'route off override' ]]
[[ $(ask web 3) == 'route off off' && $(ask web 4) == 'route off keep' && $(ask web '') == 'route off keep' ]]
unset TEST_OVERRIDE
# The import passes the answers on, and the switch does not ask again.
reset
echo '# some-off' >> "$old/config.yml"
script -qec "bash $installer --import-config $old" /dev/null <<<$'\n2' > "$root/out"
[[ $(grep -c '请选择' "$root/out") == 2 ]]
grep -Fxq '# sniffing xrayr web keep' "$conf/config.yml"
on_xrayq
# Changing the answer later works on a finished node.
script -qec "bash $menu fill_config" /dev/null <<<$'3\ny' > "$root/out"
grep -Fxq '# sniffing changed off' "$conf/config.yml"

# A rejected configuration names the source file and changes nothing.
reset
echo missing-tag > "$old/route.json"
if bash "$installer" --import-config "$old" 2>"$root/err"; then exit 1; fi
grep -Fq "unknown outboundTag in $old/route.json" "$root/err"
on_xrayr
[[ ! -e $conf && ! -e $menu && ! -e $root/usr/local/XrayQ ]]
if grep -Eq '^(start|stop|enable|disable|restart) ' "$root/systemctl.log"; then exit 1; fi
echo old-route > "$old/route.json"
bash "$installer" --import-config "$old"
on_xrayq

# XrayQ never becomes ready: XrayR returns, and the same command can retry.
reset
touch "$root/not-ready"
if bash "$installer" --import-config "$old"; then exit 1; fi
on_xrayr
[[ -x $menu && -x $root/usr/local/XrayQ/xrayq && -f $conf/config.yml ]]
rm "$root/not-ready"
echo '# edited' >> "$conf/config.yml"
bash "$installer" --import-config "$old"
on_xrayq
grep -Fxq '# edited' "$conf/config.yml"

# The operator's pipe or terminal goes away in the middle. The switch finishes
# or goes back, it never stops halfway.
until_stop() { while IFS= read -r line; do if [[ $line == '[2/5]'* ]]; then break; fi; done; }
reset
bash "$installer" --import-config "$old" 2>&1 | until_stop
on_xrayq
reset
touch "$root/not-ready"
if bash "$installer" --import-config "$old" 2>&1 | until_stop; then exit 1; fi
on_xrayr
reset
echo HUP > "$root/sig-start-xrayq"
bash "$installer" --import-config "$old"
on_xrayq
# A second Ctrl-C cannot interrupt the way back.
for sig in INT TERM; do
    reset
    echo $sig | tee "$root/sig-enable-xrayq" > "$root/sig-start-XrayR"
    if bash "$installer" --import-config "$old"; then exit 1; fi
    on_xrayr
done
# Nor does one in the last moment leave XrayR without its cron job.
reset
touch "$root/sig-cron"
bash "$installer" --import-config "$old"
on_xrayq
# A lost terminal is no answer to a question.
reset
if script -qec "bash $installer --import-config $old" /dev/null </dev/null; then exit 1; fi
on_xrayr
[[ ! -e $conf ]]
# The panel is down, so neither program can start. Only XrayR keeps trying.
reset
touch "$root/not-ready" "$state/XrayR.loop"
if bash "$installer" --import-config "$old"; then exit 1; fi
on_xrayr
# XrayQ served clients and XrayR does not come back. Only XrayQ stays.
reset
touch "$root/fail-cron" "$state/XrayR.loop"
if bash "$installer" --import-config "$old"; then exit 1; fi
[[ -e $state/xrayq.active && -e $state/xrayq.enabled && ! -e $state/XrayR.active && ! -e $state/XrayR.enabled ]]
# An earlier switch died with nothing running. A failed retry starts XrayR.
reset
bash "$installer" --import-only "$old"
rm "$state/XrayR.active"
touch "$root/not-ready"
if bash "$installer" --import-config "$old"; then exit 1; fi
on_xrayr
# The same if it died after starting an XrayQ that never gets ready.
rm "$state/XrayR.active"
touch "$state/xrayq.active"
if "$menu" migrate; then exit 1; fi
on_xrayr
# The installer must not stop at its own check before that.
for running in 0 1; do
    if (( ! running )); then rm "$state/XrayR.active"; fi
    touch "$state/xrayq.active"
    if bash "$installer" --import-config "$old"; then exit 1; fi
    on_xrayr
done
# Neither does a crash looping XrayQ block the same command.
touch "$state"/xrayq.{active,loop}
rm "$root/not-ready"
echo 'rm -f "$s/$last.loop"' > "$root/on-stop"
sed -i 's|^  stop) |  stop) . "$root/on-stop"; |' "$root/bin/systemctl"
bash "$installer" --import-config "$old"
on_xrayq
# Someone started an unfilled fresh install, it crashes in a loop. The imported
# files must not bring it up beside XrayR.
reset
bash "$installer"
touch "$state"/xrayq.{active,loop}
bash "$installer" --import-only "$old"
on_xrayr
# XrayR was off for good. A ready XrayQ then stays up after a late failure.
rm "$state"/XrayR.{active,enabled}
touch "$root/fail-cron"
if "$menu" migrate; then exit 1; fi
[[ -e $state/xrayq.active && -e $state/xrayq.enabled && ! -e $state/XrayR.active && ! -e $state/XrayR.enabled ]]
touch "$state/XrayR.enabled" # Off, but still due at the next boot.
if "$menu" migrate; then exit 1; fi
[[ -e $state/xrayq.active && -e $state/xrayq.enabled && ! -e $state/XrayR.active && ! -e $state/XrayR.enabled ]]
# Both run after an old installer: the switch finishes and points at the
# choice it could not offer without another interruption.
reset
bash "$installer" --import-only "$old"
sed -i '/^# sniffing/d' "$conf/config.yml"
touch "$state/xrayq.active"
bash "$installer" --import-config "$old" > "$root/out"
on_xrayq
grep -q '有节点还没写明嗅探方式' "$root/out"
# A wrong preset changes nothing here either.
reset
bash "$installer" --import-only "$old"
if XRAYQ_SNIFFING=all "$menu" migrate; then exit 1; fi
on_xrayr
# XrayR's configuration changed after the import. The old copy would miss it.
echo '# new node' >> "$old/config.yml"
if bash "$installer" --import-config "$old" 2> "$root/err"; then exit 1; fi
grep -q '改过' "$root/err"
on_xrayr
rm "$conf/.import-source" # An import by an older installer.
touch -d '+1 minute' "$old/config.yml"
if bash "$installer" --import-config "$old"; then exit 1; fi
on_xrayr
"$menu" migrate
on_xrayq
bash "$installer" --import-config "$old" > "$root/out" # Only a note once XrayQ serves.
grep -q '不会带到' "$root/out"
on_xrayq
# acme.sh would restart XrayR beside XrayQ at the next renewal.
reset
mkdir -p "$root/root/.acme.sh/a.example_ecc"
echo "Le_ReloadCmd='__ACME_BASE64__START_$(printf 'systemctl restart XrayR' | base64)__ACME_BASE64__END_'" > "$root/root/.acme.sh/a.example_ecc/a.example.conf"
bash "$installer" --import-config "$old" > "$root/out"
grep -q '证书续期设置还指向 XrayR.*a.example.conf' "$root/out"
rm -r "${root:?}/root"
reset
printf '    ControllerConfig:\n      CertConfig:\n        CertMode: file\n        CertFile: %s/cert/a.crt\n' "$old" >> "$old/config.yml"
bash "$installer" --import-config "$old" > "$root/out"
grep -q '证书副本' "$root/out"

# Import without switching, then switch.
reset
bash "$installer" --import-only "$old"
on_xrayr
if bash "$installer" --import-only "$old"; then exit 1; fi
"$menu" migrate
on_xrayq

# An unedited fresh install came first. It must not block the import.
for mode in --import-only --import-config; do
    reset
    bash "$installer" > "$root/out"
    grep -Fq -- "--import-config $old" "$root/out"
    [[ -e $state/xrayq.enabled ]]
    bash "$installer" "$mode" "$old"
    grep -q real-token "$conf/config.yml"
    grep -q CHANGE_ME "$conf".unused.*/config.yml
    if [[ $mode == --import-only ]]; then on_xrayr; else on_xrayq; fi
done

# Settings added by newer releases can be written out later.
sed -i '/^GeoUpdate:/,$d' "$conf/config.yml"
chmod 640 "$conf/config.yml"
echo n | "$menu" fill_config
if grep -q '^GeoUpdate:' "$conf/config.yml"; then exit 1; fi
"$menu" fill_config --yes
grep -q '^GeoUpdate:' "$conf/config.yml"
[[ $(stat -c %a "$conf/config.yml") == 640 && ! -e $conf/.config.new.yml ]]
[[ $(find "$conf" -name 'config.yml.bak.*' | wc -l) == 1 ]]
"$menu" fill_config --yes | grep '已经齐全' >/dev/null
echo 'PASS: one-command migration, refusal, rollback, signals, lost pipe, one service only, retry, changed source, certificates, manual switch, unused template, visible settings'
