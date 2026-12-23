#!/usr/bin/env bash
# Real services, sockets and crontab. Run only on a disposable GitHub runner.
# A renamed XrayQ binary stands in for XrayR: same listener, own process name.
set -euo pipefail
[[ ${RUNNER_ENVIRONMENT:-} == github-hosted && $EUID == 0 ]] || exit 1
archive=$(realpath "${1:?provide XrayQ-linux-64.zip}")
cd "$(dirname "$0")/.."
root=$(mktemp -d)
panel=''
cleanup() {
    local result=$?
    set +e
    if (( result != 0 )); then journalctl -u XrayR -u xrayq -n 60 --no-pager; fi
    if [[ -n $panel ]]; then kill "$panel"; fi
    rm -rf -- "$root"
}
trap cleanup EXIT
cat > "$root/panel.py" <<'PY'
import http.server, json
class Panel(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        self.rfile.read(int(self.headers.get('Content-Length', 0)))
        self.reply({'data': True})
    def do_GET(self):
        name = self.path.split('?')[0].rsplit('/', 1)[1]
        self.reply({
            'config': {'protocol': 'vless', 'server_port': 24555, 'network': 'tcp', 'tls': 0},
            'user': {'users': [{'id': 1, 'uuid': 'c3564f9b-b58c-47f3-9fb6-e84012699058'}]},
        }.get(name, {'alive': {}}))
    def reply(self, value):
        body = json.dumps(value).encode()
        self.send_response(200)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)
http.server.ThreadingHTTPServer(('127.0.0.1', 24556), Panel).serve_forever()
PY
python3 "$root/panel.py" & panel=$!
mkdir -p /usr/local/XrayR /etc/XrayR
unzip -q "$archive" -d "$root/pkg"
install -m 755 "$root/pkg/xrayq" /usr/local/XrayR/XrayR
cp "$root/pkg"/{geoip,geosite}.dat "$root/pkg"/{route,custom_outbound}.json /etc/XrayR/
cat > /etc/XrayR/config.yml <<'CONF'
Log:
  Level: warning
  AccessPath: # /etc/XrayR/access.Log
RouteConfigPath: /etc/XrayR/route.json
OutboundConfigPath: /etc/XrayR/custom_outbound.json
Nodes:
  - PanelType: Xboard
    ApiConfig: {ApiHost: "http://127.0.0.1:24556", ApiKey: fixture, NodeID: 1, NodeType: Vless}
    ControllerConfig: {ListenIP: 127.0.0.1, UpdatePeriodic: 5}
CONF
cat > /etc/systemd/system/XrayR.service <<'UNIT'
[Service]
Environment=XRAYQ_TRAFFIC_MODE=off XRAYQ_OFFLINE_TTL=0
WorkingDirectory=/usr/local/XrayR
ExecStart=/usr/local/XrayR/XrayR -c /etc/XrayR/config.yml
Restart=on-failure
RestartSec=2
[Install]
WantedBy=multi-user.target
UNIT
# Use this checkout instead of the published manager and the given package.
sed -e 's|^    curl --proto .*|    case $1 in */xrayq.sh\|*/xrayq.service) cp "$SRC/${1##*/}" "$2" ;; *) cp "$PKG/${1##*/}" "$2" ;; esac \|\||' \
    -e 's|^        --max-time 300 -o "$2" "$1"|        return 1|' install.sh > "$root/install.sh"
bash -n "$root/install.sh"
SRC=$PWD PKG=$(dirname "$archive")
export SRC PKG XRAYQ_READY_TIMEOUT=30
owner_of_port() { ss -Hltnp 'sport = :24555' | grep -o '"[^"]*"' | sort -u | tr -d '"' | paste -sd, -; }
wait_port() { for ((i=0; i<50; i++)); do [[ $(owner_of_port) == "$1" ]] && return; sleep 0.2; done; echo "port owner: $(owner_of_port)" >&2; return 1; }
job='55 9 * * * XrayR restart >/dev/null 2>&1'
printf '%s\n' '10 3 * * * true' "$job" | crontab -
systemctl daemon-reload
systemctl enable --now XrayR
wait_port XrayR

# XrayQ cannot start with an unsafe state directory. XrayR must come back.
mkdir -p /var/lib/xrayq
chmod 0777 /var/lib/xrayq
if bash "$root/install.sh" --import-config /etc/XrayR; then exit 1; fi
wait_port XrayR
[[ $(systemctl is-active XrayR) == active && $(systemctl is-enabled XrayR) == enabled ]]
[[ $(systemctl is-active xrayq || :) != active && $(systemctl is-enabled xrayq || :) != enabled ]]
crontab -l | grep -Fx "$job" >/dev/null
echo 'PASS: a node that cannot start leaves XrayR serving'

# Both running at once share the port without any error. Finish that state too.
chmod 0755 /var/lib/xrayq
systemctl reset-failed xrayq || :
systemctl start xrayq
xrayq wait_ready
[[ $(owner_of_port) == XrayR,xrayq ]]
bash "$root/install.sh" --import-config /etc/XrayR
wait_port xrayq
[[ $(systemctl is-active xrayq) == active && $(systemctl is-enabled xrayq) == enabled ]]
[[ $(systemctl is-active XrayR || :) != active && $(systemctl is-enabled XrayR || :) != enabled ]]
crontab -l | grep -Fx "# XrayQ 迁移时停用: $job" >/dev/null
crontab -l | grep -Fx '10 3 * * * true' >/dev/null
[[ $(systemctl is-active xrayq-geo.timer) == active ]]
echo 'PASS: both services running are reduced to XrayQ'

# The documented way back, then the ordinary single run.
systemctl disable --now xrayq
systemctl enable --now XrayR
wait_port XrayR
xrayq migrate
wait_port xrayq
echo y | xrayq uninstall
rm -f /usr/bin/xrayq /usr/bin/XrayQ
systemctl enable --now XrayR
printf '%s\n' "$job" | crontab -
wait_port XrayR
bash "$root/install.sh" --import-config /etc/XrayR
wait_port xrayq
if crontab -l | grep -Fx "$job" >/dev/null; then exit 1; fi
xrayq uninstall <<< y
echo 'PASS: rollback command, repeat, and one command from XrayR to XrayQ'
