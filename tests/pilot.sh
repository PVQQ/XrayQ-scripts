#!/usr/bin/env bash
# An isolated fake filesystem, network, accounts and service manager.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export root PATH="$root/bin:$PATH"
export pilot_archive
pilot_archive=$(realpath "${1:?provide XrayQ-linux-64.zip}")
mkdir -p "$root"/{bin,opt,etc/systemd/system,etc/XrayQ,run/lock}
echo legacy > "$root/etc/XrayQ/config.yml"
echo existing > "$root/etc/systemd/system/xrayq.service"
sed -e 's/\$EUID/0/g' -e "s|^app=/|app=$root/|;s|^conf=/|conf=$root/|;s|^state=/|state=$root/|;s|^unit=/|unit=$root/|;s|/run/lock|$root/run/lock|g" \
    -e 's/install -m 640 -g "$account"/install -m 640/' install-pilot.sh > "$root/mock"
cat > "$root/bin/curl" <<'EOF'
#!/bin/bash
set -eu
while [[ $1 != -o ]]; do shift; done
url=https://github.com/PVQQ/XrayQ/releases/latest/download/XrayQ-linux-64.zip
case "$3" in
    "$url.sha256")
        [[ ! -e $root/missing ]] || exit 22
        cp "$pilot_archive.sha256" "$2"
        if [[ -e $root/bad-name ]]; then sed -i 's/64.zip/other.zip/' "$2"; fi
        if [[ -e $root/extra ]]; then echo 'extra' >> "$2"; fi ;;
    "$url")
        cp "$pilot_archive" "$2"
        if [[ -e $root/corrupt ]]; then echo changed >> "$2"; fi ;;
    *) exit 1 ;;
esac
EOF
cat > "$root/bin/systemctl" <<'EOF'
#!/bin/bash
echo "$*" >> "$root/operations"
case $1 in
    --version) echo "systemd 257";;
    cat) exit 1;;
    daemon-reload) [[ ! -e $root/fail ]];;
    *) exit 2;;
esac
EOF
cat > "$root/bin/uname" <<'EOF'
#!/bin/bash
if [[ $1 == -s ]]; then echo Linux; else echo x86_64; fi
EOF
printf '#!/bin/bash\nif [[ -f $root/busy ]]; then echo LISTEN; fi\n' > "$root/bin/ss"
printf '#!/bin/bash\nexit 1\n' > "$root/bin/getent"
for cmd in chgrp useradd userdel; do
    printf '#!/bin/bash\necho "$0" >> "$root/accounts"\n' > "$root/bin/$cmd"
done
chmod +x "$root"/bin/*
conf=$root/etc/xrayq-pilot
state=$root/var/lib/xrayq-pilot
unit=$root/etc/systemd/system/xrayq-pilot.service
if bash "$root/mock" --owner "../bad" 24443; then exit 1; fi
mkdir -p "$state"
echo keep > "$state/pending"
if bash "$root/mock" 24443; then exit 1; fi
[[ ! -e $root/accounts && $(cat "$state/pending") == keep ]]
mv "$state" "$root/original"
ln -s "$root/missing-state" "$state"
if bash "$root/mock" 24443; then exit 1; fi
[[ ! -e $root/accounts && -L $state ]]
unlink "$state"
touch "$root/busy"
if bash "$root/mock" 24443; then exit 1; fi
[[ ! -e $root/accounts ]]
rm "$root/busy"
for case_name in missing bad-name extra corrupt; do
    touch "$root/$case_name"
    if bash "$root/mock" 24443; then exit 1; fi
    [[ ! -e $root/accounts && ! -e $unit && ! -e $conf ]]
    rm "$root/$case_name"
done
touch "$root/fail"
if bash "$root/mock" 24443; then exit 1; fi
[[ ! -e $unit && ! -e $conf && ! -e $root/opt/xrayq-pilot ]]
grep -q /userdel "$root/accounts"
rm "$root/fail"
bash "$root/mock" 24443
if bash "$root/mock" 24443; then exit 1; fi
grep -q 'SocketBindAllow=tcp:24443' "$unit"
grep -q '^      RequireREALITY: true ' "$conf/config.yml"
grep -q 'NodeID: 0' "$conf/config.yml"
grep -q '^ConnectionConfig:' "$conf/config.yml"
grep -q 'RealityFallbackSpeedLimit: 100' "$conf/config.yml"
sed -i 's/NodeID: 0/NodeID: 85/;s/CHANGE_ME/fixture/;s/panel.example.com/panel.invalid/' "$conf/config.yml"
grep -Fxq "Environment=XDG_STATE_HOME=$state" "$unit"
grep -qx 'StateDirectory=xrayq-pilot' "$unit"
if grep -q '^GeoUpdate:' "$conf/config.yml"; then exit 1; fi
"$root/opt/xrayq-pilot/xrayq" version | grep -E '^XrayQ [0-9]+\.[0-9]+\.[0-9]+ Xray-core '
"$root/opt/xrayq-pilot/xrayq" check -c "$conf/config.yml" --assets "$conf"
[[ $(cat "$root/etc/XrayQ/config.yml") == legacy && $(cat "$root/etc/systemd/system/xrayq.service") == existing ]]
if grep -Ev '^(--version|cat xrayq-pilot.service|daemon-reload)$' "$root/operations"; then exit 1; fi
if command -v systemd-analyze >/dev/null; then systemd-analyze verify "$unit"; fi
echo "PASS: port collision, cleanup, old service preserved, duplicate refused, preflight"
