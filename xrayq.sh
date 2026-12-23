#!/bin/bash

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
plain='\033[0m'

if [[ ! -t 1 || -n ${NO_COLOR:-} || ${TERM:-} == dumb ]]; then
    red='' green='' yellow='' plain=''
fi

# Color human-readable results only. Keep redirected output machine-readable.
result_line() {
    local tone=$1
    shift
    if [[ -t 1 && -z ${NO_COLOR:-} && ${TERM:-} != dumb ]]; then
        printf '\033[%sm%s\033[0m\n' "$tone" "$*"
    else
        printf '%s\n' "$*"
    fi
}

[[ $EUID == 0 ]] || { echo "请使用 root 运行 XrayQ"; exit 1; }

# Local operations remain available if the source file is missing or damaged.
source_owner() {
    local source=/usr/local/XrayQ/repository-owner
    if [[ -f $source && ! -L $source ]]; then
        owner=$(<"$source")
        if [[ $owner =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,37}[a-zA-Z0-9])?$ ]]; then
            scripts="https://raw.githubusercontent.com/$owner/XrayQ-scripts/main"
            return 0
        fi
    fi
    result_line 31 '缺少有效的下载来源，请用 install.sh --owner 指定可信的仓库所有者' >&2
    return 1
}

# A failed download must never run as an empty script or truncate the current menu.
fetch_script() {
    source_owner || return 1
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 --max-time 90 \
        -o "$2" "$scripts/$1" && [[ -s $2 ]] && bash -n "$2"
}

# Both print nothing when unknown. Showing a version must never stop anything.
current_version() {
    local text
    text=$(/usr/local/XrayQ/xrayq version 2>/dev/null) || return 0
    if [[ $text =~ ^XrayQ\ ([0-9]+\.[0-9]+\.[0-9]+(-multi\.[0-9]+)?)\  ]]; then echo "v${BASH_REMATCH[1]}"; fi
}
channel() {
    case $1 in
        *-multi.*) echo multi ;;
        v*) echo main ;;
        *) echo unknown ;;
    esac
}

# Only published Multi-SNI prereleases qualify. Never use latest as fallback.
latest_multi() (
    set -eo pipefail
    local org=$1 file
    [[ $org =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,37}[a-zA-Z0-9])?$ ]] || exit 2
    file=$(mktemp)
    trap 'rm -f -- "$file"' EXIT
    curl --proto '=https' --proto-redir '=https' -fsSL --max-time 20 --retry 2 \
        -o "$file" "https://api.github.com/repos/$org/XrayQ/releases?per_page=100" || exit 1
    if command -v jq >/dev/null; then
        jq -er '.[] | select(.draft == false and .prerelease == true) | .tag_name | select(test("^v[0-9]+[.][0-9]+[.][0-9]+-multi[.][0-9]+$"))' "$file"
    elif command -v python3 >/dev/null; then
        python3 -c 'import json,re,sys
for r in json.load(open(sys.argv[1])):
    if r.get("draft") is False and r.get("prerelease") is True and re.fullmatch(r"v[0-9]+[.][0-9]+[.][0-9]+-multi[.][0-9]+", r["tag_name"]):
        print(r["tag_name"])' "$file"
    else
        echo '查询 multi 通道需要 jq 或 python3' >&2
        exit 1
    fi | LC_ALL=C sort -V | tail -1 | grep -Ex 'v[0-9]+[.][0-9]+[.][0-9]+-multi[.][0-9]+'
)

latest_version() {
    local url
    source_owner 2>/dev/null || return 0
    if [[ ${1:-} == multi ]]; then
        latest_multi "$owner" || return 1
        return
    fi
    # The release page redirects to the newest tag.
    url=$(curl --proto '=https' --proto-redir '=https' -fsSLI --max-time 10 -w '%{url_effective}' \
        -o /dev/null "https://github.com/$owner/XrayQ/releases/latest" 2>/dev/null) || return 0
    if [[ $url =~ /releases/tag/(v[0-9]+\.[0-9]+\.[0-9]+)$ ]]; then echo "${BASH_REMATCH[1]}"; fi
}

confirm() {
    if [[ $# -gt 1 ]]; then
        echo
        read -r -p "$1 [默认$2]: " temp || return 1
        if [[ x"${temp}" == x"" ]]; then
            temp=$2
        fi
    else
        read -r -p "$1 [y/n]: " temp
    fi
    if [[ x"${temp}" == x"y" || x"${temp}" == x"Y" ]]; then
        return 0
    else
        return 1
    fi
}

confirm_restart() {
    confirm "是否重启XrayQ" "y"
    if [[ $? == 0 ]]; then
        restart
    else
        return 0
    fi
}

schedule_menu() {
    local choice
    result_line 36 '1. 查看下次执行时间    2. 应用配置    3. 暂停自动更新    0. 返回'
    read -r -p '定时任务 [0-3]: ' choice || return 1
    case $choice in
        1) geo_schedule status ;;
        2) geo_schedule apply ;;
        3) confirm '暂停规则库定时器和配置监听？' n && geo_schedule disable ;;
        0|'') return 0 ;;
        *) result_line 31 '无效的定时任务选项' >&2; return 2 ;;
    esac
}

run_installer() (
    local file
    file=$(mktemp) || exit 1
    trap 'rm -f -- "$file"' EXIT
    fetch_script install.sh "$file" || { result_line 31 "无法下载或校验安装脚本" >&2; exit 1; }
    bash "$file" --owner "$owner" "$@"
)

install() {
    local selection=main
    if [[ $# == 0 ]]; then
        read -r -p '安装通道 1) main 正式版  2) multi 实验版 [默认 1]: ' selection || return 1
        case $selection in 1|'') selection=main ;; 2) selection=multi ;; *) return 2 ;; esac
    fi
    run_installer "$selection"
}

switch_channel() {
    local target=${1:-} now
    now=$(channel "$(current_version)")
    if [[ $# == 0 ]]; then
        read -r -p "当前通道 $now，切换到 1) main 正式版  2) multi 实验版 [回车取消]: " target || return 1
        case $target in 1) target=main ;; 2) target=multi ;; '') return 0 ;; *) return 2 ;; esac
    fi
    [[ $target == main || $target == multi ]] || { echo '用法 xrayq switch main|multi' >&2; return 2; }
    if [[ $target == "$now" ]]; then echo "已在 $now 通道"; return 0; fi
    if [[ $# == 0 ]]; then
        confirm "切换到 $target 会重启正在运行的服务，main 不启用额外域名，继续吗？" n || return 0
    fi
    run_installer "$target"
}

update() {
    local now new track label=最新正式版
    now=$(current_version)
    track=$(channel "$now")
    if [[ $# == 0 ]]; then
        if [[ $track == multi ]]; then label='最新 Multi-SNI 版'; fi
        new=$(latest_version "$track") || { echo '通道查询失败，未更新' >&2; return 1; }
        result_line 36 "当前版本：${now:-未知}，$label：${new:-暂时查不到}"
        if [[ -n $new && $now == "$new" ]]; then
            confirm "已经是最新版。重新安装会重启正在运行的服务，继续吗？" "n" || return 0
        else
            confirm "更新到 ${new:-$label} 会重启正在运行的服务，继续吗？" "n" || return 0
        fi
    fi
    run_installer "${2:-latest}"
}


config() {
    echo "XrayQ在修改配置后会自动尝试重启"
    vi /etc/XrayQ/config.yml
    sleep 2
    check_status
    case $? in
        0)
            echo -e "XrayQ状态: ${green}已运行${plain}"
            ;;
        1)
            echo -e "检测到您未启动XrayQ或XrayQ自动重启失败，是否查看日志？[Y/n]" && echo
            read -r -e -p "(默认: y):" yn
            [[ -z ${yn} ]] && yn="y"
            if [[ ${yn} == [Yy] ]]; then
               show_log
            fi
            ;;
        2)
            echo -e "XrayQ状态: ${red}未安装${plain}" ;;
        3) result_line 31 "无法确认 XrayQ 状态，请运行 xrayq status" >&2 ;;
    esac
}

uninstall() {
    confirm "确定要卸载 XrayQ 吗?" "n"
    if [[ $? != 0 ]]; then
        return 0
    fi
    if grep -qsx '# Managed by XrayQ' /etc/systemd/system/xrayq-geo{.timer,-sync.path}; then
        geo_schedule disable || return 1
        if [[ -e /etc/systemd/system/xrayq-geo.service ]]; then
            systemctl stop xrayq-geo.service || return 1
        fi
        rm -f /etc/systemd/system/xrayq-geo{.timer,.service,-sync.path,-sync.service}
    fi
    systemctl stop xrayq || return 1
    systemctl disable xrayq || return 1
    rm -f /etc/systemd/system/xrayq.service || return 1
    systemctl daemon-reload || return 1
    rm -rf /etc/XrayQ/ /usr/local/XrayQ/ || return 1

    echo ""
    echo -e "卸载成功，如果你想删除此脚本，则退出脚本后运行 ${green}rm /usr/bin/xrayq -f${plain} 进行删除"
    echo ""

}

# Type=simple reports "active" while the panel is still being contacted.
# The local control socket is created only after every node has started.
wait_ready() {
    local pid current limit=${XRAYQ_READY_TIMEOUT:-90} deadline remaining
    [[ $limit =~ ^[1-9][0-9]{0,3}$ ]] || return 2
    pid=$(systemctl show -p MainPID --value xrayq) || return 1
    [[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
    deadline=$((SECONDS + limit))
    while (( SECONDS < deadline )); do
        current=$(systemctl show -p MainPID --value xrayq) || return 1
        [[ $current == "$pid" ]] && systemctl is-active --quiet xrayq || return 1
        remaining=$((deadline - SECONDS))
        (( remaining > 0 )) || return 1
        if timeout -k 2 "$remaining" /usr/local/XrayQ/xrayq reload-geo -c /etc/XrayQ/config.yml --pid "$pid" --probe >/dev/null 2>&1; then
            systemctl is-active --quiet xrayq &&
                [[ $(systemctl show -p MainPID --value xrayq) == "$pid" ]]
            return
        fi
        sleep 1
    done
    return 1
}

service_action() {
    local action=$1 result=0 state
    case $action in
        status) systemctl status xrayq --no-pager -l || result=$? ;;
        log) journalctl -u xrayq.service -e --no-pager -f || result=$? ;;
        *)
            systemctl "$action" xrayq || result=$?
            if (( result == 0 )); then
                case $action in
                    start|restart) wait_ready || result=$? ;;
                    stop)
                        state=$(systemctl show -p ActiveState --value xrayq) || result=$?
                        if (( result == 0 )) && [[ $state != inactive ]]; then result=1; fi ;;
                esac
            fi
            if (( result != 0 )); then
                echo -e "${red}未确认 XrayQ 操作成功（$action），请运行 xrayq status 查看状态。${plain}" >&2
            else
                case $action in
                    start|restart) result_line 32 'XrayQ 已就绪' ;;
                    stop) result_line 32 'XrayQ 已停止' ;;
                    enable) result_line 32 '已开启 XrayQ 开机自启' ;;
                    disable) result_line 32 '已关闭 XrayQ 开机自启' ;;
                esac
            fi ;;
    esac
    return "$result"
}

start() { service_action start "$@"; }
stop() { service_action stop "$@"; }
restart() { service_action restart "$@"; }
status() { service_action status "$@"; }
enable() { service_action enable "$@"; }
disable() { service_action disable "$@"; }
show_log() { service_action log "$@"; }

update_shell() (
    local file
    file=$(mktemp /usr/bin/.xrayq.XXXXXX) || exit 1
    trap 'rm -f -- "$file"' EXIT
    fetch_script xrayq.sh "$file" || { result_line 31 "无法下载或校验管理脚本" >&2; exit 1; }
    chmod 755 "$file" && mv -fT -- "$file" /usr/bin/xrayq || exit 1
    result_line 32 "管理脚本升级成功，请重新运行 XrayQ"
)

# 0 active, 1 stopped, 2 absent, 3 unknown or transitioning
check_status() {
    local state
    [[ -f /etc/systemd/system/xrayq.service ]] || return 2
    state=$(systemctl show -p ActiveState --value xrayq) || return 3
    case $state in
        active) return 0 ;;
        inactive|failed) return 1 ;;
        *) return 3 ;;
    esac
}

check_enabled() {
    temp=$(systemctl is-enabled xrayq)
    if [[ x"${temp}" == x"enabled" ]]; then
        return 0
    else
        return 1;
    fi
}

check_uninstall() {
    check_status
    if [[ $? != 2 ]]; then
        echo ""
        echo -e "${red}XrayQ已安装，请不要重复安装${plain}"
        return 1
    else
        return 0
    fi
}

check_install() {
    check_status
    if [[ $? == 2 ]]; then
        echo ""
        echo -e "${red}请先安装XrayQ${plain}"
        return 1
    else
        return 0
    fi
}

show_status() {
    local now
    now=$(current_version)
    if [[ -n $now ]]; then echo -e "当前版本: ${green}${now}${plain}"; fi
    if [[ -n $now ]]; then echo "更新通道: $(channel "$now")"; fi
    check_status
    case $? in
        0)
            echo -e "XrayQ状态: ${green}已运行${plain}"
            show_enable_status
            ;;
        1)
            echo -e "XrayQ状态: ${yellow}未运行${plain}"
            show_enable_status
            ;;
        2)
            echo -e "XrayQ状态: ${red}未安装${plain}" ;;
        3) result_line 31 "无法确认 XrayQ 状态，请运行 xrayq status" >&2 ;;
    esac
}

show_enable_status() {
    check_enabled
    if [[ $? == 0 ]]; then
        echo -e "是否开机自启: ${green}是${plain}"
    else
        echo -e "是否开机自启: ${red}否${plain}"
    fi
}

show_XrayQ_version() {
    echo -n "XrayQ 版本："
    /usr/local/XrayQ/xrayq version
    local new track label=最新正式版
    track=$(channel "$(current_version)")
    echo "更新通道: $track"
    if [[ $track == multi ]]; then label='最新 Multi-SNI 版'; fi
    new=$(latest_version "$track")
    result_line 36 "$label：${new:-暂时查不到}"
    echo ""
}

check_config() (
    cd /usr/local/XrayQ || exit 1
    if [[ ! -t 1 || -n ${NO_COLOR:-} || ${TERM:-} == dumb ]]; then
        ./xrayq check -c /etc/XrayQ/config.yml "$@"
        exit $?
    fi
    local rc=0
    ./xrayq check -c /etc/XrayQ/config.yml "$@" || rc=$?
    if (( rc )); then result_line 31 "配置检查失败（退出码 $rc）" >&2
    else result_line 32 '配置检查通过'; fi
    exit "$rc"
)

# Both files must pass the same checks before and after downloading. A failed
# live reload restores the on-disk pair and never falls back to a restart.
update_geo() (
    set -euo pipefail
    umask 077
    local dir=/etc/XrayQ bin=/usr/local/XrayQ/xrayq
    local url
    local -a plan
    local -A source sums
    local tmp old="$dir/.geo-previous" file pid='' state changed=0 moved=0 saved=0
    [[ $# == 0 || ( $# == 1 && ( $1 == rollback || $1 == snapshot || $1 == scheduled ) ) ]] ||
        { echo "用法 xrayq update_geo [rollback|snapshot]" >&2; exit 2; }
    mkdir -p /run/lock
    exec 9>/run/lock/XrayQ-install.lock
    flock -n 9 || { result_line 31 "已有安装或更新进程" >&2; exit 1; }
    [[ -d $dir && ! -L $dir && ! -L $old && ( ! -e $old || -d $old ) ]] ||
        { echo "规则库目录异常" >&2; exit 1; }
    tmp=$(mktemp -d "$dir/.geo.XXXXXXXX")
    live_reload() {
        [[ $(systemctl show -p MainPID --value xrayq) == "$pid" ]] &&
            "$bin" reload-geo -c "$dir/config.yml" --pid "$pid" "$@"
    }
    finish_geo() {
        local result=$? f
        trap - EXIT HUP INT TERM
        set +e
        if (( result != 0 )); then
            if (( changed )); then
                result_line 31 "未完成更新，恢复原规则库" >&2
                for f in geoip.dat geosite.dat; do
                    cp -p "$old/$f" "$tmp/$f" && mv -fT "$tmp/$f" "$dir/$f" ||
                        { echo "请检查备份 $old 和 $tmp" >&2; exit 1; }
                done
                if [[ -n $pid ]]; then
                    live_reload || result_line 31 "无法确认内存状态，请核对服务日志。未重启服务。" >&2
                fi
            fi
            if (( saved )); then mv -T "$old" "$tmp/original" || exit 1; fi
            if (( moved )); then mv -T "$tmp/prior" "$old" || exit 1; fi
        fi
        rm -rf -- "$tmp"
        exit "$result"
    }
    trap finish_geo EXIT
    trap 'exit 1' HUP INT TERM
    download_geo() {
        curl -q --globoff --proto '=https' --proto-redir '=https' -fsSL --retry 2 --connect-timeout 15 \
            --max-time 180 --max-filesize "$3" -o "$2" "$1"
    }
    geo_sums() {
        local f
        for f in geoip.dat geosite.dat; do
            download_geo "${sums[$f]}" "$tmp/sum" 1024 || return 1
            awk -v f="$f" -v upstream="${source[$f]##*/}" 'NR!=1 || (NF!=1 && NF!=2) || length($1)!=64 || $1 !~ /^[[:xdigit:]]+$/ || (NF==2 && $2!=f && $2!=upstream) { exit 1 }
                {print $1"  "f} END {if (NR!=1) exit 1}' "$tmp/sum" || return 1
        done
    }
    mkdir "$tmp/new" "$tmp/original"
    for file in geoip.dat geosite.dat; do
        [[ -f $dir/$file && ! -L $dir/$file ]] || { result_line 31 "缺少常规文件 $dir/$file" >&2; exit 1; }
        cp -p "$dir/$file" "$tmp/original/"
    done
    case ${1:-latest} in
        rollback)
            for file in geoip.dat geosite.dat; do
                [[ -f $old/$file && ! -L $old/$file ]] || { result_line 31 "没有完整的上一版规则库" >&2; exit 1; }
                cp -p "$old/$file" "$tmp/new/"
            done ;;
        snapshot)
            source_owner || exit 1
            url="https://raw.githubusercontent.com/$owner/XrayQ/main/release/geodata"
            download_geo "$url/SHA256SUMS" "$tmp/SHA256SUMS" 2048
            awk 'NF!=2 || length($1)!=64 || $1 !~ /^[[:xdigit:]]+$/ ||
                (NR==1 && $2!="geoip.dat") || (NR==2 && $2!="geosite.dat") {exit 1}
                END {if (NR!=2) exit 1}' "$tmp/SHA256SUMS"
            for file in geoip.dat geosite.dat; do
                download_geo "$url/$file.gz" "$tmp/$file.gz" 67108864
                gzip -dc "$tmp/$file.gz" >"$tmp/new/$file"
            done
            (cd "$tmp/new" && sha256sum -c ../SHA256SUMS) ;;
        latest|scheduled)
            "$bin" geo-plan -c "$dir/config.yml" >"$tmp/plan"
            mapfile -t plan <"$tmp/plan"
            [[ ${#plan[@]} == 5 ]] || { result_line 31 '请先升级到支持 GeoUpdate 的 XrayQ' >&2; exit 1; }
            # An already queued job may race a config save or boot-time sync.
            if [[ ${1:-} == scheduled ]] && { [[ ${plan[0]} == disabled ]] ||
                ! grep -Fqx "OnCalendar=${plan[0]}" /etc/systemd/system/xrayq-geo.timer; }; then
                echo '定时更新已关闭或执行时间已改变，跳过旧任务'
                exit 0
            fi
            source[geoip.dat]=${plan[1]}
            source[geosite.dat]=${plan[2]}
            sums[geoip.dat]=${plan[3]}
            sums[geosite.dat]=${plan[4]}
            geo_sums >"$tmp/SHA256SUMS"
            if (cd "$dir" && sha256sum --status -c "$tmp/SHA256SUMS"); then
                result_line 36 "规则库相同，跳过下载和重载"
                exit 0
            fi
            for file in geoip.dat geosite.dat; do
                download_geo "${source[$file]}" "$tmp/new/$file" 134217728
            done
            geo_sums >"$tmp/after"
            cmp -s "$tmp/SHA256SUMS" "$tmp/after" || { echo "上游版本已变，请重试" >&2; exit 1; }
            (cd "$tmp/new" && sha256sum -c ../SHA256SUMS) ;;
    esac
    # Resolve relative config paths from the main service's WorkingDirectory.
    (cd "${bin%/*}" && check_config --assets "$tmp/new")
    if cmp -s "$dir/geoip.dat" "$tmp/new/geoip.dat" && cmp -s "$dir/geosite.dat" "$tmp/new/geosite.dat"; then
        result_line 36 "规则库相同，保留现有备份"
        exit 0
    fi
    state=$(systemctl show -p ActiveState --value xrayq)
    case $state in
        active)
            pid=$(systemctl show -p MainPID --value xrayq)
            [[ $pid =~ ^[1-9][0-9]*$ ]] && live_reload --probe ||
                { result_line 31 "服务不支持热更新或无法确认进程，保留原库。请先升级 XrayQ。" >&2; exit 1; } ;;
        inactive|failed) ;;
        *) echo "服务正在切换，请稍后重试" >&2; exit 1 ;;
    esac
    for file in geoip.dat geosite.dat; do cmp -s "$dir/$file" "$tmp/original/$file"; done
    # Defer ordinary termination during the two renames and acknowledgement.
    trap '' HUP INT TERM
    if [[ -d $old ]]; then
        mv -T "$old" "$tmp/prior"
        moved=1
    fi
    mv -T "$tmp/original" "$old"
    saved=1
    changed=1
    for file in geoip.dat geosite.dat; do mv -fT "$tmp/new/$file" "$dir/$file"; done
    if [[ -n $pid ]]; then
        live_reload
        result_line 32 "GeoIP 和 GeoSite 已生效，服务进程未重启。"
    else
        [[ $(systemctl show -p ActiveState --value xrayq) == "$state" ]]
        result_line 36 "服务未运行，规则库将在启动时生效。"
    fi
)

geo_schedule() (
    set -euo pipefail
    local base=/etc/systemd/system/xrayq-geo t file calendar action=${1:-status}
    local updated=0
    case $action in
        status) systemctl list-timers --all xrayq-geo.timer; exit ;;
        enable|apply|sync|disable) ;;
        *) echo '用法 xrayq geo_schedule [apply|disable|status]' >&2; exit 2 ;;
    esac
    mkdir -p /run/lock
    exec 8>/run/lock/XrayQ-geo-schedule.lock
    flock -w 30 8 || { echo '另一个进程正在设置更新计划' >&2; exit 1; }
    for file in "$base.timer" "$base.service" "$base-sync.path" "$base-sync.service"; do
        if [[ -L $file || ( -e $file && ( ! -f $file || $(head -n1 "$file") != '# Managed by XrayQ' ) ) ]]; then
            echo "保留已有的自定义文件 $file" >&2
            exit 1
        fi
    done
    case $action in
        enable|apply|sync)
            /usr/local/XrayQ/xrayq reload-geo --help | grep -- '--probe' >/dev/null ||
                { result_line 31 '请先升级到支持 Geo 热更新的 XrayQ' >&2; exit 1; }
            t=$(mktemp -d)
            trap 'rm -rf -- "$t"' EXIT
            /usr/local/XrayQ/xrayq geo-plan -c /etc/XrayQ/config.yml >"$t/plan"
            IFS= read -r calendar <"$t/plan"
            [[ $calendar == disabled ]] || { [[ -n $calendar ]] && systemd-analyze calendar "$calendar" >/dev/null; } ||
                { result_line 31 '无效的定时计划，保留原设置' >&2; exit 1; }
            # No polling daemon. The path unit remains active even with the
            # timer off, so saving Enabled: true can turn it back on.
            if [[ $action != sync ]]; then
                cat >"$t/sync.path" <<'UNIT'
# Managed by XrayQ
[Unit]
Description=Watch XrayQ Geo update settings

[Path]
PathChanged=/etc/XrayQ/config.yml

[Install]
WantedBy=multi-user.target
UNIT
                cat >"$t/sync.service" <<'UNIT'
# Managed by XrayQ
[Unit]
Description=Sync XrayQ Geo timer after config changes and at boot
ConditionPathExists=/etc/XrayQ/config.yml

[Service]
Type=oneshot
ExecStart=/usr/bin/xrayq geo_schedule sync
UMask=0077
NoNewPrivileges=yes

[Install]
WantedBy=multi-user.target
UNIT
                for file in sync.path sync.service; do
                    command install -m 644 "$t/$file" "$base-$file"
                done
                systemctl daemon-reload
                systemctl enable xrayq-geo-sync.path xrayq-geo-sync.service
                systemctl start xrayq-geo-sync.path
            fi
            if [[ $calendar == disabled ]]; then
                if [[ -e $base.timer ]]; then systemctl disable --now xrayq-geo.timer; fi
                echo 'GeoUpdate.Enabled 为 false，已关闭定时更新。仍可运行 xrayq update_geo。'
                exit 0
            fi
            cat >"$t/service" <<'UNIT'
# Managed by XrayQ
[Unit]
Description=Verify and reload XrayQ GeoIP and GeoSite
After=network-online.target
Wants=network-online.target
ConditionPathExists=/etc/XrayQ/config.yml

[Service]
Type=oneshot
ExecStart=/usr/bin/xrayq update_geo scheduled
TimeoutStartSec=30min
Nice=10
UMask=0077
NoNewPrivileges=yes
UNIT
            cat >"$t/timer" <<UNIT
# Managed by XrayQ
[Unit]
Description=Scheduled XrayQ Geo update

[Timer]
OnCalendar=$calendar
Persistent=true
Unit=xrayq-geo.service

[Install]
WantedBy=timers.target
UNIT
            for file in service timer; do
                if ! cmp -s "$t/$file" "$base.$file"; then
                    command install -m 644 "$t/$file" "$base.$file"
                    updated=1
                fi
            done
            if (( updated )); then systemctl daemon-reload; fi
            if ! systemctl is-enabled --quiet xrayq-geo.timer; then systemctl enable xrayq-geo.timer; fi
            if (( updated )) || ! systemctl is-active --quiet xrayq-geo.timer; then
                systemctl restart xrayq-geo.timer
            fi
            result_line 32 "已启用规则更新，时间为 $calendar。运行 xrayq geo_schedule status 查看下次执行时间。" ;;
        disable)
            for file in -sync.path -sync.service .timer; do
                if [[ -e $base$file ]]; then systemctl disable --now "xrayq-geo$file" || exit 1; fi
            done
            echo '定时器和配置监听已暂停。要在升级后仍保持关闭，请设置 GeoUpdate.Enabled: false。' ;;
    esac
)

# Ask one sniffing question. Enter keeps the marked choice.
ask_sniffing() {
    local title=$1 nodes=$2 answer=$3 enter=$4 number=3 line
    if (( can_override )); then
        {
            echo
            echo "$title"
            while IFS= read -r line; do echo "  $line"; done <<<"$nodes"
            echo '按域名分流和拦截 BT 通常需要嗅探。请选择：'
            echo '  1) 开启，识别 http、tls、quic，仅用于路由，保留原始目的地址'
            echo '  2) 开启，识别 http、tls、quic'
            echo '  3) 关闭嗅探'
            echo '  4) 保持不变'
        } >&2
        while :; do
            read -r -p "请输入 1-4，直接回车选 4（$enter）: " line ||
                { echo '没有读到选择，已取消' >&2; return 3; }
            case $line in
                1) echo route; return ;;
                2) echo override; return ;;
                3) echo off; return ;;
                4|'') echo "$answer"; return ;;
            esac
        done
    fi
    # Older binaries cannot reliably turn RouteOnly off. Use their original choices.
    local keep=0 choices=1-3
    case $answer in route) number=5 ;; xrayr) number=1 ;; web) number=2 ;; keep) number=4; keep=1 ;; esac
    {
        echo
        echo "$title"
        while IFS= read -r line; do echo "  $line"; done <<<"$nodes"
        echo '按域名分流和拦截 BT 通常需要嗅探。请选择：'
        echo '  1) 开启，识别 http、tls、quic、fakedns（XrayR 的默认效果）'
        echo '  2) 开启，只识别 http、tls（旧版默认）'
        echo '  3) 关闭嗅探'
        if (( keep )); then echo '  4) 保持不变'; choices=1-4; fi
        if (( can_route )); then
            echo '  5) 识别 http、tls、quic，仅用于路由，保留原始目的地址（新版默认）'
            choices+=',5'
        fi
    } >&2
    while :; do
        # A closed terminal is no answer.
        read -r -p "请输入 $choices，直接回车选 $number（$enter）: " line ||
            { echo '没有读到选择，已取消' >&2; return 3; }
        case ${line:-$number} in
            5) if (( can_route )); then echo route; return; fi ;;
            1) echo xrayr; return ;;
            2) echo web; return ;;
            3) echo off; return ;;
            4) if (( keep )); then echo keep; return; fi ;;
        esac
    done
}

# Print three answers: for nodes that never mention sniffing, for nodes that
# turned it off, and for nodes with their own Sniffing section. XRAYQ_SNIFFING
# answers the first one without prompts and leaves the others as they are.
supports_route() {
    "$1" import-config --help 2>/dev/null | grep -F 'route (http' >/dev/null
}

choose_sniffing() {
    local bin=$1 file=$2 unset_mode=$3 enter=$4 off_mode=off own_mode=keep all unset disabled own
    local can_route=0 can_override=0 help
    help=$("$bin" import-config --help 2>/dev/null) || return 1
    if [[ $help == *"override (http"* ]]; then can_override=1; fi
    if [[ $help == *"route (http"* ]]; then
        can_route=1
        if [[ $unset_mode == web ]]; then unset_mode=route; enter='仅用于路由'; fi
    fi
    all=$("$bin" import-config -c "$file" --list-sniffing 2>/dev/null) ||
        { echo '无法读取配置里的节点，请运行 xrayq check 检查' >&2; return 1; }
    unset=$(sed -n 's/^unset //p' <<<"$all")
    disabled=$(sed -n 's/^disabled //p' <<<"$all")
    own=$(sed -n 's/^configured //p' <<<"$all")
    if [[ -n ${XRAYQ_SNIFFING:-} ]]; then
        unset_mode=$XRAYQ_SNIFFING
        case $unset_mode in
            override) (( can_override )) || { result_line 31 '请先升级 XrayQ 以支持目标改写模式' >&2; return 2; } ;;
            route) (( can_route )) || { result_line 31 '请先升级 XrayQ 以支持仅路由模式' >&2; return 2; } ;;
            xrayr|web|off) ;;
            *) echo 'XRAYQ_SNIFFING 只能是 route、override、xrayr、web 或 off' >&2; return 2 ;;
        esac
    elif [[ -t 0 ]]; then
        if [[ -n $unset ]]; then
            unset_mode=$(ask_sniffing '这些节点没有写明域名嗅探设置：' "$unset" "$unset_mode" "$enter") || return
        fi
        if [[ -n $disabled ]]; then
            off_mode=$(ask_sniffing '这些节点原来关闭了域名嗅探（DisableSniffing: true）：' "$disabled" off '继续关闭') || return
        fi
        if [[ -n $own ]]; then
            own_mode=$(ask_sniffing '这些节点已经写了 Sniffing 设置：' "$own" keep '保持不变') || return
        fi
    elif [[ -n $unset ]]; then
        echo "没有写明嗅探设置的节点使用 $unset_mode，其他节点保持不变。" >&2
    fi
    echo "$unset_mode $off_mode $own_mode"
}

# Older configurations omit settings added by XrayQ. Write them out with the
# values already in effect. A running service reloads the file once.
fill_config() (
    set -euo pipefail
    umask 077
    local conf=/etc/XrayQ/config.yml new=/etc/XrayQ/.config.new.yml tmp backup yes=0 sniffing='' first second third
    while (( $# )); do
        case $1 in
            --yes) yes=1 ;;
            --sniffing) sniffing=${2:-}; yes=1; shift ;;
            *) echo '用法 xrayq fill_config [--yes]' >&2; exit 2 ;;
        esac
        shift
    done
    tmp=$(mktemp -d)
    trap 'rm -rf -- "$tmp" "$new"' EXIT
    /usr/local/XrayQ/xrayq import-config --help | grep -- '--list-sniffing' >/dev/null ||
        { result_line 31 '请先运行 xrayq update 升级' >&2; exit 1; }
    # Pressing Enter keeps what a node on XrayQ does today.
    if (( ! yes )); then sniffing=$(choose_sniffing /usr/local/XrayQ/xrayq "$conf" web '保持现在的效果')
    elif [[ -z $sniffing ]]; then
        sniffing='web off keep'
        if supports_route /usr/local/XrayQ/xrayq; then sniffing='route off keep'; fi
    fi
    read -r first second third <<<"$sniffing"
    /usr/local/XrayQ/xrayq import-config -c "$conf" --output "$tmp/config.yml" --fallback-limit 0 \
        --sniffing "$first" --disabled-sniffing "$second" --configured-sniffing "$third"
    if cmp -s "$conf" "$tmp/config.yml"; then result_line 36 '新增设定已经齐全，配置没有改动。'; exit 0; fi
    # Relative paths and assets resolve exactly as they do for the service.
    cp "$tmp/config.yml" "$new"
    if ! (cd /usr/local/XrayQ && ./xrayq check -c "$new" >"$tmp/check" 2>&1); then
        cat "$tmp/check" >&2
        result_line 31 '补齐后的配置没有通过检查，原文件没有改动' >&2
        exit 1
    fi
    if (( ! yes )) && systemctl is-active --quiet xrayq; then
        if ! confirm '写入后节点会自动重载，现有连接会断开一次，继续吗？' 'n'; then exit 0; fi
    fi
    backup=$(mktemp "$conf.bak.XXXXXXXX")
    cp -p -- "$conf" "$backup"
    chmod --reference="$conf" "$new"
    chown --reference="$conf" "$new"
    mv -fT -- "$new" "$conf"
    result_line 32 "已把新增设定写进 $conf。除了你选的嗅探设置，取值和之前的实际效果相同。原文件备份在 $backup。"
)

# A local REALITY override can differ from the short IDs and key the panel puts
# in subscriptions. The node then starts normally but rejects every client.
local_reality_nodes() {
    local bin=/usr/local/XrayQ/xrayq
    if "$bin" import-config --help 2>/dev/null | grep -- '--list-local-reality' >/dev/null; then
        "$bin" import-config -c "$1" --list-local-reality
        return
    fi
    # Releases before 1.0.2. This reads block style only.
    awk '
      function done_node() { if (enabled && !panel) print (node ? node : 1); enabled=panel=0 }
      { line=$0; sub(/^[[:space:]]*#.*/, "", line); sub(/[[:space:]]#.*/, "", line); line=tolower(line) }
      line ~ /^[[:space:]]*(-[[:space:]]*)?paneltype[[:space:]]*:/ { done_node(); node++ }
      line ~ /^[[:space:]]*enablereality[[:space:]]*:[[:space:]]*["\047]?true/ { enabled=1 }
      line ~ /^[[:space:]]*disablelocalrealityconfig[[:space:]]*:[[:space:]]*["\047]?true/ { panel=1 }
      END { done_node() }
    ' "$1"
}

# XrayR outside systemd, for example in Docker. The XrayR management script has
# the same process name, but it is a shell.
stray_xrayr() {
    local pid exe
    command -v pgrep >/dev/null || return 1
    for pid in $(pgrep -x XrayR || :); do
        if grep -qs '/XrayR\.service$' "/proc/$pid/cgroup"; then continue; fi
        exe=$(readlink "/proc/$pid/exe" 2>/dev/null) || :
        case ${exe##*/} in ''|bash|sh|dash|busybox) continue ;; esac
        return 0
    done
    return 1
}

# Certificate renewals that still write to XrayR's directory or restart XrayR.
# acme.sh stores its reload command as base64.
old_renewals() {
    local file
    for file in /root/.acme.sh/*/*.conf /etc/letsencrypt/renewal/*.conf /etc/letsencrypt/renewal-hooks/*/*; do
        [[ -f $file ]] || continue
        {
            cat "$file"
            sed -n 's/.*__ACME_BASE64__START_\([^_]*\)__ACME_BASE64__END_.*/\1/p' "$file" |
                while IFS= read -r line; do base64 -d <<<"$line" || :; echo; done
        } 2>/dev/null | grep -i xrayr >/dev/null && echo "$file"
    done
    return 0
}

# One step from an imported configuration to a running XrayQ. Nothing stops
# before the checks pass. Until XrayQ is ready, starts at boot and no old cron
# job can revive XrayR, any failure puts the previous services back.
migrate() (
    set -euo pipefail
    umask 077
    local old=XrayR.service conf=/etc/XrayQ/config.yml app=/usr/local/XrayQ/xrayq
    local tmp nodes backup='' others sniffing='web off keep' asked=0 stopped=0 force=0 switching=0 ready=0 cert_jobs=0
    local has_old=0 old_active=0 old_enabled=0 new_active=0 new_enabled=0 default=web enter='保持默认'
    say() {
        local tone=36
        case $* in
            *失败*|*没有完成*|*没有正常*) tone=31 ;;
            注意*|*请检查*|*请先*|*没有改动*|*还不能*|*还没写明*) tone=33 ;;
            迁移完成*|已恢复*|*已经就绪*|已注释*) tone=32 ;;
        esac
        result_line "$tone" "$*" 2>/dev/null || :
    }
    fail() { result_line 31 "XrayQ: $*" >&2 || :; exit 1; }
    is_enabled() { [[ $(systemctl is-enabled "$1" 2>/dev/null || :) == enabled ]]; }
    while (( $# )); do
        case $1 in
            --force) force=1 ;;
            --asked) asked=1 ;; # The installer has just put these questions.
            *) fail '用法 xrayq migrate [--force]' ;;
        esac
        shift
    done
    [[ -f /etc/systemd/system/xrayq.service && -f $conf ]] ||
        fail '还没有导入配置，请运行 install.sh --import-config /etc/XrayR'
    mkdir -p /run/lock
    exec 7>/run/lock/XrayQ-migrate.lock
    flock -n 7 || fail '另一个迁移正在进行'
    tmp=$(mktemp -d)

    # Exactly one service may stay up. Both can hold the same ports, and the
    # kernel would then split the clients between them without any error.
    restore() {
        local keep_new=0 unit
        say '迁移没有完成，正在恢复原来的服务。'
        # An earlier switch may have died after starting an XrayQ that never
        # got ready. XrayR is the one still meant to run.
        if (( old_enabled && ! ready )); then old_active=1; fi
        if (( old_active )); then
            systemctl stop xrayq
            # A simple service reports success before it can fail to bind.
            systemctl start "$old" && sleep 2
            if systemctl is-active --quiet "$old"; then
                say '已恢复 XrayR，节点继续由它提供服务。'
            elif (( ready )); then
                systemctl stop "$old"
                systemctl start xrayq
                keep_new=1
                say '恢复 XrayR 失败，改为保留 XrayQ。请运行 systemctl status XrayR xrayq。'
            else
                say 'XrayR 也没有正常启动，systemd 会继续重试它。两个程序都起不来，请先检查面板和网络。'
            fi
        elif (( ready )); then
            # Nothing else served clients before, and XrayQ does now.
            keep_new=1
            say 'XrayQ 已经就绪，继续由它提供服务。'
        elif (( ! new_active )); then
            systemctl stop xrayq
        fi
        # Never remove the only remaining boot entry.
        if (( keep_new )); then
            systemctl enable xrayq.service
            if (( has_old )) && is_enabled xrayq.service; then systemctl disable "$old"; fi
        else
            if (( old_enabled )); then systemctl enable "$old"; fi
            if (( old_enabled )) && ! is_enabled "$old"; then
                say 'XrayR 的自启没能恢复，请手动运行 systemctl enable XrayR。'
            elif (( ! new_enabled || (old_active && old_enabled) )); then
                systemctl disable xrayq.service
            fi
        fi
        for unit in "$old" xrayq.service; do
            say "$unit：$(systemctl is-active --quiet "$unit" && echo 运行中 || echo 未运行)，$(is_enabled "$unit" && echo 开机自启 || echo 不自启)"
        done
        say '修好后运行 xrayq migrate 重试，不用重新导入。'
    }
    # Nothing may interrupt the way back, neither a second Ctrl-C nor a closed
    # terminal or pipe.
    finish() {
        trap '' HUP INT TERM PIPE
        trap - EXIT
        set +e
        if (( $1 != 0 && switching )); then restore; fi
        rm -rf -- "$tmp"
        exit "$1"
    }
    trap 'finish $?' EXIT
    trap 'exit 1' HUP INT TERM PIPE

    say '[1/5] 检查配置'
    if [[ $(systemctl show -p LoadState --value "$old") == loaded ]]; then
        has_old=1 default=xrayr enter='和 XrayR 一样'
        # A crash looping service is activating most of the time.
        case $(systemctl show -p ActiveState --value "$old") in active|activating|reloading) old_active=1 ;; esac
        if is_enabled "$old"; then old_enabled=1; fi
    fi
    if systemctl is-active --quiet xrayq; then new_active=1; fi
    if is_enabled xrayq.service; then new_enabled=1; fi
    # An interrupted switch leaves XrayR stopped but enabled. Nothing serves
    # clients then, so a failure has to bring it back.
    if (( old_enabled && ! new_active )); then old_active=1; fi

    check_config >"$tmp/check" 2>&1 || { cat "$tmp/check" >&2; fail '配置检查没有通过，服务没有改动'; }
    nodes=$(local_reality_nodes "$conf" | paste -sd, -) || fail '无法读取节点列表，服务没有改动'
    # Clients already use XrayQ if it is the only one running.
    if [[ -n $nodes ]] && (( ! force && (old_active || ! new_active) )); then
        say "第 $nodes 个节点启用了本地 REALITY（EnableREALITY: true）。"
        say 'XrayQ 优先用本地的 PrivateKey 和 ShortIds，XrayR 则会合并面板下发的值。两边不一致时客户端会全部连不上。'
        say "想沿用面板的值，在 $conf 里把这些节点的 PrivateKey 留空并删掉 ShortIds。"
        fail '服务没有改动。核对后运行 xrayq migrate --force 继续'
    fi
    # It would keep the port and split the clients.
    if stray_xrayr; then
        fail '还有不受 systemd 管理的 XrayR 进程（例如 Docker 容器），请先停掉它。服务没有改动'
    fi
    if command -v crontab >/dev/null; then
        LC_ALL=C crontab -l >"$tmp/before" 2>"$tmp/err" ||
            grep -q '^no crontab for' "$tmp/err" || fail '读取 root crontab 失败，服务没有改动'
    else
        : >"$tmp/before"
    fi
    # Comment out the complete line and keep the original for rollback. Leave
    # environment assignments alone, other jobs may rely on them.
    : >"$tmp/jobs"
    awk -v jobs="$tmp/jobs" '
      /^[[:space:]]*#/ || /^[[:space:]]*[[:alpha:]_][[:alnum:]_]*[[:space:]]*=/ || tolower($0) !~ /xrayr/ { print; next }
      { print "# XrayQ 迁移时停用: " $0; print > jobs }
    ' "$tmp/before" >"$tmp/after"
    stopped=$(wc -l <"$tmp/jobs")
    cert_jobs=$(grep -Eic 'acme|certbot|lego|cert' "$tmp/jobs") || :

    # Nobody is connected yet, so this cannot interrupt anyone. Ask here, while
    # every service is still untouched.
    if (( ! new_active )); then
        if "$app" import-config --help 2>/dev/null | grep -- '--list-sniffing' >/dev/null; then
            if (( ! asked )); then
                sniffing=$(choose_sniffing "$app" "$conf" "$default" "$enter") || fail '没有完成嗅探选择，服务没有改动'
            fi
            /usr/bin/xrayq fill_config --yes --sniffing "$sniffing" >"$tmp/fill" 2>&1 ||
                { cat "$tmp/fill" >&2; fail '新增设定没有写进配置文件，服务没有改动'; }
        else
            say '这个版本的 XrayQ 还不能选择嗅探方式，没写过 Sniffing 的节点只识别 http、tls。升级后运行 xrayq fill_config 可以修改。'
        fi
    fi

    say '[2/5] 停止 XrayR'
    # The operator may be connected through this very node. From here on, losing
    # the terminal or a pipe must not leave the switch half done.
    trap '' HUP PIPE
    switching=1
    if (( ! new_active )); then systemctl stop xrayq || fail '无法停止正在反复重启的 XrayQ'; fi
    if (( has_old )); then systemctl stop "$old" || fail '无法停止 XrayR'; fi

    say '[3/5] 启动 XrayQ，等待所有节点就绪'
    if (( ! new_active )); then
        systemctl reset-failed xrayq 2>/dev/null || :
        systemctl start xrayq || fail 'XrayQ 启动失败'
    fi
    if ! wait_ready; then
        journalctl -u xrayq -n 15 --no-pager -o cat 2>/dev/null || :
        fail 'XrayQ 没有就绪，原因见上面的日志'
    fi
    ready=1

    say '[4/5] 开启 XrayQ 自启，关闭 XrayR 自启'
    systemctl enable xrayq.service || fail '无法开启 XrayQ 自启'
    is_enabled xrayq.service || fail '未能确认 XrayQ 开机自启'
    if (( has_old )); then
        systemctl disable "$old" || fail '无法关闭 XrayR 自启'
        if is_enabled "$old"; then fail 'XrayR 仍会开机自启'; fi
    fi

    say '[5/5] 停用旧的定时任务'
    if (( stopped )); then
        mkdir -p /var/backups
        backup=$(mktemp /var/backups/xrayq-crontab.XXXXXXXX)
        cp "$tmp/before" "$backup"
        # A rollback after this point would have to put the lines back.
        trap '' INT TERM
        crontab -l >"$tmp/current" && cmp -s "$tmp/current" "$tmp/before" || fail 'crontab 刚刚被改过，请重试'
        crontab "$tmp/after" || fail '无法更新 crontab'
    fi
    switching=0
    trap 'exit 1' INT TERM

    # The node already serves clients. Report the rest instead of rolling back.
    # A lost terminal must not stop this halfway either.
    /usr/bin/xrayq geo_schedule apply >"$tmp/geo" 2>&1 ||
        echo '警告：规则库定时更新没有设置成功，稍后运行 xrayq geo_schedule apply。' >>"$tmp/geo"
    cat "$tmp/geo" || :
    say ''
    say '迁移完成。XrayQ 正在运行，已设为开机自启。'
    if (( has_old )); then say 'XrayR 已停止，不再开机自启，程序和配置都保留着。'; fi
    if (( stopped )); then
        say "已注释 $stopped 行提到 XrayR 的 crontab，原文备份在 $backup。"
        if (( cert_jobs )); then
            say "注意：其中 $cert_jobs 行看起来和证书有关。请用 crontab -e 检查，把 XrayR restart 改成 xrayq restart 后恢复，否则证书可能不再续期。"
        fi
    fi
    others=$(old_renewals | paste -sd' ' -)
    if [[ -n $others ]]; then
        say "注意：这些证书续期设置还指向 XrayR：$others。续期时会更新旧目录，甚至重新启动 XrayR。请把证书目标改到 /etc/XrayQ，重载命令改成 xrayq restart。"
    elif (( has_old )) && grep -Eq '^[^#]*CertMode:[[:space:]]*["'\'']?file' "$conf" && grep -Eq '^[^#]*(Cert|Key)File:[[:space:]]*["'\'']?/etc/XrayQ/' "$conf"; then
        say '注意：XrayQ 用的是 /etc/XrayQ 里的证书副本。如果有程序在续期 /etc/XrayR 里的原文件，请改成更新 /etc/XrayQ。'
    fi
    others=$(grep -lis xrayr /etc/crontab /etc/cron.d/* /etc/cron.hourly/* /etc/cron.daily/* /etc/cron.weekly/* /etc/cron.monthly/* | paste -sd' ' -) || :
    if [[ -n $others ]]; then say "注意：这些系统任务也提到了 XrayR，请手动检查：$others"; fi
    if (( new_active )) && "$app" import-config -c "$conf" --list-sniffing 2>/dev/null | grep '^unset ' >/dev/null; then
        say '有节点还没写明嗅探方式。运行 xrayq fill_config 可以选择，并把 XrayQ 新增的设定写进配置，现有连接会断开一次。'
    fi
    say '请用客户端连一次，一两分钟后到面板看流量和在线 IP。'
    say '要退回 XrayR：systemctl disable --now xrayq && systemctl enable --now XrayR'
)

install_warp() (
    set -euo pipefail
    if command -v warp-cli >/dev/null; then result_line 36 "WARP 已安装"; exit 0; fi
    local tempdir key=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
    local list=/etc/apt/sources.list.d/cloudflare-client.list
    # shellcheck disable=SC1091
    . /etc/os-release
    case "$ID:${VERSION_CODENAME:-}" in
        debian:bookworm|debian:trixie|ubuntu:jammy|ubuntu:noble|ubuntu:resolute) ;;
        *) echo "请按 Cloudflare 官方说明安装 warp-cli，再用 xrayq warp register" >&2; exit 1 ;;
    esac
    [[ ! -L $key && ! -L $list ]] || exit 1
    tempdir=$(mktemp -d)
    trap 'rm -rf -- "$tempdir"' EXIT
    printf 'deb [signed-by=%s] https://pkg.cloudflareclient.com/ %s main\n' "$key" "$VERSION_CODENAME" > "$tempdir/list"
    if [[ -e $list ]] && ! cmp -s "$list" "$tempdir/list"; then
        echo "检测到已有的 Cloudflare 软件源，请手动安装 cloudflare-warp" >&2; exit 1
    fi
    apt-get update
    apt-get install -y --no-install-recommends ca-certificates curl gnupg
    curl --proto '=https' --proto-redir '=https' -fsSL --max-time 60 \
        -o "$tempdir/key" https://pkg.cloudflareclient.com/pubkey.gpg
    gpg --batch --dearmor -o "$tempdir/key.gpg" "$tempdir/key"
    install -Dm644 "$tempdir/key.gpg" "$key"
    install -Dm644 "$tempdir/list" "$list"
    apt-get update
    apt-get install -y cloudflare-warp
    systemctl enable --now warp-svc
    result_line 32 "已安装。请单独运行 xrayq warp register 阅读提示并注册。"
)

warp() {
    if [[ ${1:-} == install ]]; then install_warp; return; fi
    case ${1:-} in
        register|connect|status|disconnect) ;;
        *) echo "用法 xrayq warp install|register|connect|status|disconnect"; return 2 ;;
    esac
    command -v warp-cli >/dev/null || { echo "请先安装 WARP 客户端" >&2; return 1; }
    case $1 in
        register)
            if warp-cli registration show >/dev/null 2>&1; then
                echo "已有 WARP 注册，保持不变"
                return 0
            fi
            warp-cli registration new
            ;;
        connect)
            result_line 36 "将 WARP 设为本机代理模式，端口 40000"
            warp-cli registration show >/dev/null &&
                warp-cli mode proxy && warp-cli proxy port 40000 &&
                warp-cli connect && warp-cli status
            ;;
        status) warp-cli status ;;
        disconnect) warp-cli disconnect ;;
    esac
}

show_usage() {
    echo "XrayQ 管理脚本使用方法: "
    echo "------------------------------------------"
    echo "XrayQ              - 显示管理菜单 (功能更多)"
    echo "xrayq wait_ready   - 等待当前进程就绪"
    echo "xrayq start        - 启动 XrayQ"
    echo "xrayq stop         - 停止 XrayQ"
    echo "xrayq restart      - 重启 XrayQ"
    echo "xrayq status       - 查看 XrayQ 状态"
    echo "xrayq enable       - 设置 XrayQ 开机自启"
    echo "xrayq disable      - 取消 XrayQ 开机自启"
    echo "xrayq log          - 查看 XrayQ 日志"
    echo "xrayq update       - 更新当前通道"
    echo "xrayq switch main|multi - 切换正式版或 Multi-SNI 实验版"
    echo "xrayq update_shell - 更新管理脚本"
    echo "xrayq install      - 安装 XrayQ"
    echo "xrayq uninstall    - 卸载 XrayQ"
    echo "xrayq check        - 检查本地配置（可指定 -c 文件）"
    echo "xrayq update_geo   - 热更新 MetaCubeX 规则，追加 rollback 可回滚"
    echo "xrayq geo_schedule apply|disable|status - 管理定时更新"
    echo "xrayq fill_config  - 把 XrayQ 新增的设定写进现有 config.yml"
    echo "xrayq migrate      - 导入配置后一键切换：停用 XrayR，启动 XrayQ 并设为自启"
    echo "xrayq warp         - 可选 WARP 管理，支持 install/register/connect/status/disconnect"
    echo "xrayq version      - 查看 XrayQ 版本"
    echo "------------------------------------------"
}

run_menu_action() {
    local num action tag
    echo -e "
  ${green}XrayQ 后端管理脚本，${plain}${red}不适用于docker${plain}
  ${green}0.${plain} 修改配置
————————————————
  ${green}1.${plain} 安装 XrayQ
  ${green}2.${plain} 更新 XrayQ
  ${green}3.${plain} 卸载 XrayQ
————————————————
  ${green}4.${plain} 启动 XrayQ
  ${green}5.${plain} 停止 XrayQ
  ${green}6.${plain} 重启 XrayQ
  ${green}7.${plain} 查看 XrayQ 状态
  ${green}8.${plain} 查看 XrayQ 日志
————————————————
  ${green}9.${plain} 设置 XrayQ 开机自启
 ${green}10.${plain} 取消 XrayQ 开机自启
————————————————
 ${green}11.${plain} 查看安装与更新来源
 ${green}12.${plain} 查看 XrayQ 版本 
 ${green}13.${plain} 升级维护脚本
 ${green}14.${plain} 预检配置
 ${green}15.${plain} 更新 GeoIP 和 GeoSite
 ${green}16.${plain} 回滚规则库
 ${green}17.${plain} 管理 WARP 本机代理
———————— 配置与维护 ————————
 ${green}18.${plain} 补齐配置与选择嗅探方式 (fill_config)
 ${green}19.${plain} 管理规则库定时更新 (geo_schedule)
 ${green}20.${plain} 使用仓库规则库快照 (update_geo snapshot)
 ${green}21.${plain} 从已导入的 XrayR 配置切换服务 (migrate)
 ${green}22.${plain} 等待服务就绪 (wait_ready)
 ${green}23.${plain} 检查未来 14 天内到期的证书 (check certs)
 ${green}24.${plain} 安装指定版本 (update vX.Y.Z)
 ${green}25.${plain} 查看命令行帮助
 ${green}26.${plain} 切换版本通道 (main / multi)
 ${green} q.${plain} 退出
 "
 #后续更新可加入上方字符串中
    show_status
    echo && read -r -p "请输入选择 [0-26/q]: " num || { menu_again=0; return 0; }

    case "${num}" in
        0) config
        ;;
        1) check_uninstall && install
        ;;
        2) check_install && update
        ;;
        3) check_install && uninstall
        ;;
        4) check_install && start
        ;;
        5) check_install && stop
        ;;
        6) check_install && confirm "重启将断开现有连接，继续吗？" n && restart
        ;;
        7) check_install && status
        ;;
        8) check_install && show_log
        ;;
        9) check_install && enable
        ;;
        10) check_install && disable
        ;;
        11) if source_owner; then echo "https://github.com/$owner/XrayQ/releases/latest"; echo "$scripts"; fi
        ;;
        12) check_install && show_XrayQ_version
        ;;
        14) check_config
        ;;
        15) update_geo
        ;;
        16) update_geo rollback
        ;;
        17) read -r -p "WARP 操作 (install/register/connect/status/disconnect): " action
            warp "$action"
        ;;
        18) check_install && fill_config ;;
        19) check_install && schedule_menu ;;
        20) check_install && confirm '使用仓库快照替换当前规则库？' n && update_geo snapshot ;;
        21) check_install || return 1
            confirm '将停用 XrayR 并启动 XrayQ，现有连接会断开。继续切换吗？' n || return 0
            migrate ;;
        22) if wait_ready; then result_line 32 'XrayQ 已就绪'
            else result_line 31 '未确认 XrayQ 就绪，请检查服务状态与日志。' >&2; return 1; fi ;;
        23) check_install && check_config certs --within 336h ;;
        24) check_install || return 1
            read -r -p '版本号 (vX.Y.Z，回车取消): ' tag || return 1
            [[ -n $tag ]] || return 0
            [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-multi\.[0-9]+)?$ ]] || { result_line 31 '版本号格式错误' >&2; return 2; }
            confirm "安装 $tag 将重启正在运行的服务，继续吗？" n && update 0 "$tag" ;;
        25) show_usage ;;
        26) check_install && switch_channel ;;
        q|Q) menu_again=0; return 0 ;;
        13) update_shell
        ;;
        *) echo -e "${red}请输入有效选项 [0-26/q]${plain}"
        ;;
    esac
}


show_menu() {
    local menu_again=1 rc key
    while (( menu_again )); do
        run_menu_action
        rc=$?
        (( menu_again )) || return "$rc"
        printf '\n'
        read -r -p '按回车返回主菜单，输入 q 退出: ' key || return "$rc"
        [[ $key != q && $key != Q ]] || return "$rc"
    done
}

if [[ $# -gt 0 ]]; then
    case $1 in
        "resolve_multi") latest_multi "${2:-}" ;;
        "switch") [[ $# == 2 ]] && check_install 0 && switch_channel "$2" ;;
        "wait_ready") wait_ready ;;
        "check") shift; check_config "$@"
        ;;
        "geo_schedule"|"geo_weekly") shift; geo_schedule "$@"
        ;;
        # Older guides use this name after a manual switch.
        "choose_sniffing") shift; choose_sniffing "$@"
        ;;
        "migrate"|"finish_migration") shift; migrate "$@"
        ;;
        "fill_config") shift; fill_config "$@"
        ;;
        "update_geo") shift; update_geo "$@"
        ;;
        "rollback_geo") update_geo rollback
        ;;
        "warp") shift; warp "$@"
        ;;
        "start") check_install 0 && start 0
        ;;
        "stop") check_install 0 && stop 0
        ;;
        "restart") check_install 0 && restart 0
        ;;
        "status") check_install 0 && status 0
        ;;
        "enable") check_install 0 && enable 0
        ;;
        "disable") check_install 0 && disable 0
        ;;
        "log") check_install 0 && show_log 0
        ;;
        "update") check_install 0 && update 0 "${2:-}"
        ;;
        "config") config "$@"
        ;;
        "install") check_uninstall 0 && install 0
        ;;
        "uninstall") check_install 0 && uninstall 0
        ;;
        "version") check_install 0 && show_XrayQ_version 0
        ;;
        "update_shell") update_shell
        ;;
        *) show_usage
    esac
else
    show_menu
fi
