#!/usr/bin/env bash
# Run only on the disposable GitHub runner, in its unprivileged user manager.
set -euo pipefail
[[ ${RUNNER_ENVIRONMENT:-} == github-hosted && $EUID != 0 ]] || exit 1
cd "$(dirname "$0")/.."
export XDG_RUNTIME_DIR=/run/user/$(id -u)
systemctl --user show-environment >/dev/null
root=$(mktemp -d)
units=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
name=xrayq-test-${root##*.}
base=$units/$name
conf=$root/config.yml
mkdir -p "$units"
cleanup() {
    set +e
    systemctl --user disable --now "$name"{-sync.path,-sync.service,.timer}
    rm -f -- "$base"{-sync.path,-sync.service,.timer,.service}
    systemctl --user daemon-reload
    rm -rf -- "$root"
}
trap cleanup EXIT

# The fixture's planner only returns a calendar or the disabled sentinel.
cat >"$root/planner" <<'EOF'
#!/bin/sh
case $1 in
    reload-geo) echo --probe ;;
    geo-plan) cat "$3" ;;
    *) exit 1 ;;
esac
EOF
sed -e 's/\$EUID/0/g; s/systemctl /systemctl --user /g; s/multi-user.target/default.target/g' \
    -e "s|/etc/systemd/system/|$units/|g; s|xrayq-geo|$name|g" \
    -e "s|/usr/bin/xrayq|$root/menu|g; s|/usr/local/XrayQ/xrayq|$root/planner|g" \
    -e "s|/etc/XrayQ/config.yml|$conf|g; s|/run/lock|$root/lock|g" \
    xrayq.sh >"$root/menu"
chmod +x "$root/menu" "$root/planner"
wait_for() {
    for ((i=0; i<100; i++)); do
        if [[ $(systemctl --user show --value -p ActiveState "$name.timer") == "$1" ]] &&
            ! systemctl --user is-active --quiet "$name-sync.service"; then return; fi
        sleep 0.1
    done
    systemctl --user status "$name"{-sync.path,-sync.service,.timer} || true
    exit 1
}
echo 'Sun *-*-* 09:55:00 UTC' >"$conf"
"$root/menu" geo_schedule apply
wait_for active
echo disabled >"$conf"
wait_for inactive
echo 'Wed *-*-* 04:15:00 America/New_York' >"$conf.new"
mv "$conf.new" "$conf"
wait_for active
grep -Fxq 'OnCalendar=Wed *-*-* 04:15:00 America/New_York' "$base.timer"
echo 'PASS: systemd observed an in-place save and an atomic replacement'
