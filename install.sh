#!/usr/bin/env bash
# New hosts default to main. Installed binaries carry their own update channel.
set -euo pipefail
umask 022

app=/usr/local/XrayQ
conf=/etc/XrayQ
unit=/etc/systemd/system/xrayq.service
manager=/usr/bin/xrayq
alias_path=/usr/bin/XrayQ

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

die() { result_line 31 "XrayQ: $*" >&2; exit 1; }
fetch() {
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 --connect-timeout 15 \
        --max-time 300 -o "$2" "$1"
    [[ -s "$2" ]] || die "下载内容为空 $1"
}

# A fresh install that nobody has filled in yet can make way for an import.
unused_config() {
    grep -Eq '^[[:space:]]*ApiKey:[[:space:]]*["'"'"']?CHANGE_ME' "$conf/config.yml" 2>/dev/null &&
        ! systemctl is-active --quiet xrayq
}

# What an import copies and an administrator edits. XrayR's own scripts replace
# the geo files, so leave those out.
source_state() {
    (cd "$1" && find . -maxdepth 1 -type f \( -name '*.yml' -o -name '*.json' -o -name 'rulelist*' \) -exec sha256sum {} + | LC_ALL=C sort -k2)
}

# Imports before this record existed only leave the file times to compare.
source_changed() {
    if [[ -f $conf/.import-source ]]; then
        [[ $(source_state "$1") != "$(<"$conf/.import-source")" ]]
    else
        [[ $1/config.yml -nt $conf/config.yml ]]
    fi
}

[[ $EUID == 0 ]] || die "请使用 sudo bash install.sh"
[[ $(uname -s) == Linux ]] || die "需要 Linux"
command -v systemctl >/dev/null || die "需要 systemd"
# Pin the trusted source at first install. Updates reuse it, including after a reboot.
owner=PVQQ
if [[ ${1:-} == --owner ]]; then
    owner=${2:-}
    [[ $# -ge 2 ]] || die '请指定仓库所有者'
    shift 2
elif [[ -f "$app/repository-owner" && ! -L "$app/repository-owner" ]]; then
    owner=$(<"$app/repository-owner")
fi
[[ $owner =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,37}[a-zA-Z0-9])?$ ]] || die '请用 --owner 指定可信的 GitHub 组织名或用户名'
releases="https://github.com/$owner/XrayQ/releases"
scripts="https://raw.githubusercontent.com/$owner/XrayQ-scripts/main"
source_dir=''
cutover=0
# --import-config moves a machine over in one step. --import-only stops after
# preparing the files and leaves the switch to xrayq migrate.
if [[ ${1:-} == --import-config || ${1:-} == --import-only ]]; then
    [[ $# -ge 2 && $2 =~ ^/[a-zA-Z0-9._/-]+$ && ! -L $2 ]] || die '指定不含空格的绝对配置目录'
    if [[ $1 == --import-config ]]; then cutover=1; fi
    source_dir=$(realpath -e -- "$2") || die '配置目录不存在'
    [[ $source_dir != / && $source_dir =~ ^/[a-zA-Z0-9._/-]+$ && -d $source_dir && -f $source_dir/config.yml ]] || die '需要包含 config.yml 的源目录'
    [[ $conf/ != "$source_dir/"* ]] || die '不能将配置导入源目录内部'
    shift 2
    if (( cutover )); then
        result_line 33 '检查全部通过后会自动停用 XrayR、启动 XrayQ，现有连接会断开一次。失败会自动恢复 XrayR。'
        # Repeat safely after an earlier import or an interrupted switch.
        if [[ -f $conf/config.yml ]] && ! unused_config; then
            if source_changed "$source_dir"; then
                if systemctl is-active --quiet xrayq && ! systemctl is-active --quiet XrayR; then
                    result_line 33 "注意：$source_dir 在上次导入之后改过，这些改动不会带到 $conf。"
                else
                    die "$source_dir 在上次导入之后改过，沿用旧副本会漏掉这些改动，服务没有改动。
要重新导入，先运行 systemctl stop xrayq; mv $conf $conf.old，再运行同一条命令。
要沿用现在的 $conf，运行 xrayq migrate。"
                fi
            fi
            result_line 36 "已有 $conf，沿用它继续切换，不重新导入。"
            source_dir=''
        fi
    fi
fi
[[ $# -le 1 ]] || die "用法 bash install.sh [--owner OWNER] [--import-config /etc/XrayR | --import-only /etc/XrayR] [main|multi|latest|vX.Y.Z[-multi.N]]"
case $(uname -m) in
    x86_64|amd64) arch=64 ;;
    arm64|aarch64) arch=arm64-v8a ;;
    s390x) arch=s390x ;;
    *) die "暂不支持该 CPU 架构 $(uname -m)" ;;
esac

if ! command -v curl >/dev/null || ! command -v unzip >/dev/null; then
    if command -v apt-get >/dev/null; then
        apt-get update
        apt-get install -y --no-install-recommends ca-certificates curl unzip
    elif command -v dnf >/dev/null; then
        dnf install -y ca-certificates curl unzip
    elif command -v yum >/dev/null; then
        yum install -y ca-certificates curl unzip
    else
        die "请先安装 ca-certificates、curl 和 unzip"
    fi
fi
for tool in sha256sum flock install mktemp; do
    command -v "$tool" >/dev/null || die "缺少命令 $tool"
done
mkdir -p /run/lock
exec 9>/run/lock/XrayQ-install.lock
flock -n 9 || die "另一个安装进程正在运行"

tmp=$(mktemp -d)
declare -a changed=()
active=0
new_service=0
restarted=0
staged=''
import_stage=''
created_app=0
replaced=''
cleanup() {
    local result=$? i dest
    trap '' HUP INT TERM PIPE
    set +e
    if [[ -n $import_stage && $import_stage == "$conf.import."* ]]; then rm -rf -- "$import_stage"; fi
    if [[ -n $staged ]]; then rm -f -- "$staged"; fi
    if [[ -n $replaced && ! -e $conf ]]; then mv -T -- "$replaced" "$conf"; fi
    if (( result != 0 && ${#changed[@]} )); then
        result_line 33 "安装未完成，正在恢复原文件。" >&2
        if (( new_service )); then systemctl disable xrayq >/dev/null 2>&1; fi
        for ((i=${#changed[@]}-1; i>=0; i--)); do
            dest=${changed[i]}
            if [[ -e $tmp/old-$i || -L $tmp/old-$i ]]; then
                mv -fT -- "$tmp/old-$i" "$dest" || {
                    result_line 33 "还原失败，备份保留在 $tmp/old-$i" >&2
                    exit 1
                }
            else
                rm -f -- "$dest"
            fi
        done
        systemctl daemon-reload
        if (( restarted )); then
            systemctl restart xrayq || echo "请用 journalctl -u xrayq 检查旧服务" >&2
        fi
    fi
    if (( result != 0 && created_app )); then
        rmdir -- "$app" 2>/dev/null || :
    fi
    rm -rf -- "$tmp"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM PIPE

# Stage each replacement on the destination filesystem. Keep a private rollback copy.
replace_file() {
    local src=$1 dest=$2 mode=$3 i=${#changed[@]}
    [[ ! -d $dest ]] || die "目标是目录 $dest"
    if [[ -e $dest || -L $dest ]]; then cp -a -- "$dest" "$tmp/old-$i"; fi
    staged=$(mktemp "$dest.new.XXXXXX")
    install -m "$mode" "$src" "$staged"
    changed+=("$dest")
    mv -fT -- "$staged" "$dest"
    staged=''
}

archive="XrayQ-linux-$arch.zip"
before=''
if [[ -x $app/xrayq ]] && before=$("$app/xrayq" version 2>/dev/null) && [[ $before =~ ^XrayQ\ ([0-9]+\.[0-9]+\.[0-9]+(-multi\.[0-9]+)?)\  ]]; then
    before=v${BASH_REMATCH[1]}
else
    before=''
fi
tag=${1:-latest}
if [[ $tag == latest || $tag == -latest || $tag == --latest ]]; then
    if [[ $before == *-multi.* ]]; then tag=multi; else tag=main; fi
fi
case $tag in
    main) tag=latest; url=$releases/latest/download ;;
    multi)
        fetch "$scripts/xrayq.sh" "$tmp/manager"
        bash -n "$tmp/manager"
        grep -q '^latest_multi()' "$tmp/manager" || die '管理脚本尚未支持 multi'
        tag=$(bash "$tmp/manager" resolve_multi "$owner") || die '无法获取 Multi-SNI 版本，保留原通道'
        [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+-multi\.[0-9]+$ ]] || die '无效的 Multi-SNI 版本'
        url=$releases/download/$tag ;;
    *)
        tag=v${tag#v}
        [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-multi\.[0-9]+)?$ ]] || die "请指定 main、multi 或有效版本号"
        url=$releases/download/$tag ;;
esac
label=$tag
if [[ $tag == latest ]]; then
    # For display only. The release page redirects to the newest tag.
    found=$(curl --proto '=https' --proto-redir '=https' -fsSLI --max-time 10 -w '%{url_effective}' \
        -o /dev/null "$releases/latest" 2>/dev/null) || found=''
    label=最新正式版
    if [[ $found =~ /releases/tag/(v[0-9]+\.[0-9]+\.[0-9]+)$ ]]; then label="最新正式版 ${BASH_REMATCH[1]}"; fi
fi
result_line 36 "正在下载 XrayQ $label ($arch)${before:+，当前版本 $before}"
fetch "$url/$archive.sha256" "$tmp/checksum"
[[ $(awk 'END{print NR}' "$tmp/checksum") == 1 ]] || die "校验文件格式无效"
read -r hash name < "$tmp/checksum"
[[ $hash =~ ^[[:xdigit:]]{64}$ && $name == "$archive" ]] || die "校验文件格式无效"
fetch "$url/$archive" "$tmp/$archive"
(cd "$tmp" && printf '%s  %s\n' "$hash" "$archive" | sha256sum -c -)
assets=(config.yml dns.json route.json custom_inbound.json custom_outbound.json rulelist geoip.dat geosite.dat)
mkdir "$tmp/unpacked"
unzip -q "$tmp/$archive" xrayq "${assets[@]}" -d "$tmp/unpacked"
for item in xrayq "${assets[@]}"; do
    file="$tmp/unpacked/$item"
    [[ -f $file && ! -L $file ]] || die "压缩包内容无效 $item"
done
chmod 755 "$tmp/unpacked/xrayq"
version=$("$tmp/unpacked/xrayq" version)
[[ $version =~ ^XrayQ\ ([0-9]+\.[0-9]+\.[0-9]+(-multi\.[0-9]+)?)\ Xray-core\ [^[:space:]]+$ ]] ||
    die "无法确认 XrayQ 程序和内核版本"
after=v${BASH_REMATCH[1]}
[[ ( $tag == latest && $after != *-multi.* ) || $after == "$tag" ]] || die "程序版本与指定版本不一致"
change=''
if [[ -n $before && $before != "$after" ]]; then change="（$before → $after）"; elif [[ -n $before ]]; then change='（版本没有变化）'; fi
[[ -s $tmp/manager ]] || fetch "$scripts/xrayq.sh" "$tmp/manager"
bash -n "$tmp/manager"
grep -q '^wait_ready() {' "$tmp/manager" && grep -q '^migrate() (' "$tmp/manager" || die '管理脚本还未更新，请稍后再试'
if [[ ! -e $unit ]]; then
    fetch "$scripts/xrayq.service" "$tmp/unit"
    grep -q '^ExecStart=/usr/local/XrayQ/xrayq ' "$tmp/unit" || die "服务文件无效"
fi
state=$(systemctl show -p ActiveState --value xrayq) || die '无法确认服务状态，未更新'
case $state in
    active) active=1 ;;
    inactive|failed) ;;
    activating)
        # Waiting between crashes. There is nothing to protect, and an update
        # may be the repair.
        [[ $(systemctl show -p SubState --value xrayq) == auto-restart ]] || die '服务正在启动，稍后重试' ;;
    *) die '服务正在切换或状态未知，稍后重试' ;;
esac

# An ordinary update never rewrites an existing configuration. Always run
# the candidate's checks before replacing a live service, regardless of core version.
switching=0
if [[ -n $before && ( ( $before == *-multi.* && $after != *-multi.* ) || ( $before != *-multi.* && $after == *-multi.* ) ) ]]; then
    switching=1
fi
if (( active )) || { (( switching )) && [[ -z $source_dir ]] && ! unused_config; }; then
    (cd "$app" && "$tmp/unpacked/xrayq" check -c "$conf/config.yml") ||
        die "新版未通过现有配置预检，原文件和服务保持不变"
fi
if [[ -n $source_dir ]]; then
    (( active == 0 )) || die '新服务已运行，取消导入'
    # A template nobody edited holds nothing to lose. Keep a copy anyway.
    if [[ -f $conf/config.yml ]]; then
        unused_config || die "已有配置 $conf。要用它完成切换，请运行 xrayq migrate"
    elif [[ -e $conf || -L $conf ]]; then
        die "目录被占用 $conf"
    fi
    bad=$(find "$source_dir" ! -type d ! -type f -print -quit)
    [[ -z $bad ]] || die '配置目录内有符号链接或特殊文件，取消导入'
    import_stage=$(mktemp -d "$conf.import.XXXXXXXX")
    source_state "$source_dir" > "$tmp/source-state"
    cp -RP --no-preserve=mode,ownership -- "$source_dir/." "$import_stage/"
    bad=$(find "$import_stage" ! -type d ! -type f -print -quit)
    [[ -z $bad ]] || die '复制时配置目录发生变化'
    chmod -R u+rwX,go-rwx "$import_stage"
    install -m 600 "$tmp/source-state" "$import_stage/.import-source"
    for item in "${assets[@]}"; do
        if [[ ! -e $import_stage/$item ]]; then
            install -m 600 "$tmp/unpacked/$item" "$import_stage/$item"
        fi
    done
    # Nothing runs from this copy yet, so the question costs nobody a connection.
    # Releases before 1.0.2 cannot write the answer.
    choice=()
    if "$tmp/unpacked/xrayq" import-config --help | grep -- '--list-sniffing' >/dev/null; then
        sniffing=$(bash "$tmp/manager" choose_sniffing "$tmp/unpacked/xrayq" "$import_stage/config.yml" xrayr '和 XrayR 一样') ||
            die '没有完成嗅探选择，保留原服务和文件'
        read -r first second third <<<"$sniffing"
        choice=(--sniffing "$first" --disabled-sniffing "$second" --configured-sniffing "$third")
    elif (( ! cutover )); then
        result_line 33 '这个版本的 XrayQ 还不能选择嗅探方式，没写过 Sniffing 的节点只识别 http、tls。'
    fi
    "$tmp/unpacked/xrayq" import-config -c "$import_stage/config.yml" --output "$tmp/source-config.yml" "${choice[@]}" ||
        die '无法准备导入副本，保留原服务和文件'
    result_line 33 '导入旧配置时，未设置 REALITY 回落限速的节点会补上 100 Kbps。已有设置保持不变。'
    rewrite_paths() {
        awk -v from="$source_dir/" -v to="$1/" '
            tolower($0) ~ /^[[:space:]]*[[:alnum:]_]*(file|path)[[:space:]]*:/ {
                i = index($0,from)
                if (i && substr($0,1,i-1) ~ /:[[:space:]]*["\047]?$/)
                    $0 = substr($0,1,i-1) to substr($0,i+length(from))
            }
            { print }
        ' "$tmp/source-config.yml" > "$import_stage/config.yml"
        chmod 600 "$import_stage/config.yml"
        # The stock XrayR template mentions its own directory in comments.
        if sed -E 's/^[[:space:]]*#.*//; s/[[:space:]]#.*//' "$import_stage/config.yml" | grep -F -- "$source_dir/" >/dev/null; then
            die '配置中仍有指向旧目录的路径，请检查后重试'
        fi
    }
    rewrite_paths "$import_stage"
    mkdir -p -- "${app%/*}"
    if [[ ! -d $app ]]; then
        mkdir -- "$app"
        created_app=1
    fi
    if (cd "$app" && "$tmp/unpacked/xrayq" check -c "$import_stage/config.yml" --assets "$import_stage") >"$tmp/check" 2>&1; then
        notes=$(grep -c 'is deprecated' "$tmp/check") || :
        result_line 32 "配置检查通过。$( (( notes == 0 )) || echo "有 $notes 条旧协议或旧写法的提醒，不影响使用，可用 xrayq check 查看。")"
    else
        # Point at the file the administrator has to edit, not at the copy.
        sed "s#$import_stage#$source_dir#g" "$tmp/check" | grep -v 'is deprecated' >&2 || :
        die "导入的配置未通过预检，保留原服务和文件。改好 $source_dir 里的文件后，重新运行同一条命令"
    fi
    rewrite_paths "$conf"
else
    mkdir -p "$app" "$conf"
    for item in "${assets[@]}"; do
        if [[ ! -e "$conf/$item" && ! -L "$conf/$item" ]]; then
            replace_file "$tmp/unpacked/$item" "$conf/$item" 600
        fi
    done
fi
if [[ $after == *-multi.* && -z $source_dir && ! -e $conf/multi-sni.yml && ! -L $conf/multi-sni.yml ]]; then
    printf '%s\n' '# Xboard 父节点 ID 和额外域名，每个目标使用 443 端口。' '# 113:' '#   - www.example.org' > "$tmp/multi-sni.yml"
    replace_file "$tmp/multi-sni.yml" "$conf/multi-sni.yml" 600
fi
replace_file "$tmp/unpacked/xrayq" "$app/xrayq" 755
printf '%s\n' "$owner" > "$tmp/repository-owner"
replace_file "$tmp/repository-owner" "$app/repository-owner" 644
replace_file "$tmp/manager" "$manager" 755
if [[ ! -e $alias_path && ! -L $alias_path ]]; then
    changed+=("$alias_path")
    ln -s "$manager" "$alias_path"
fi
if [[ ! -e $unit ]]; then
    replace_file "$tmp/unit" "$unit" 644
    systemctl daemon-reload
    if [[ -z $source_dir ]]; then
        new_service=1
        systemctl enable xrayq
    fi
fi
if [[ -n $source_dir ]]; then
    if [[ -e $conf ]]; then
        replaced=$(mktemp -d "$conf.unused.XXXXXXXX")
        mv -T -- "$conf" "$replaced"
        result_line 36 "未填写的模板已移到 $replaced"
        # The fresh install enabled this service. An import must not.
        systemctl disable xrayq
    fi
    # A service that kept crashing on the old files would start serving with
    # the imported ones, next to XrayR.
    if [[ $state == activating ]]; then systemctl stop xrayq; fi
    mv -nT -- "$import_stage" "$conf"
    [[ ! -e $import_stage ]] || die '目标目录被占用，未覆盖'
    import_stage=''
    if (( cutover )); then
        result_line 32 "配置已导入 $conf"
    else
        result_line 32 "配置已导入 $conf，XrayR 没有改动。准备好后运行 xrayq migrate 切换。"
    fi
elif (( active && cutover )) &&
    { [[ $(systemctl is-enabled XrayR 2>/dev/null || :) == enabled ]] || systemctl is-active --quiet XrayR; }; then
    # The switch is unfinished. Only xrayq migrate can go back to XrayR, so let
    # it judge whether this version gets ready.
    systemctl restart xrayq || :
elif (( active )); then
    restarted=1
    systemctl restart xrayq
    "$manager" wait_ready && systemctl is-active --quiet xrayq ||
        die "未确认新版进程就绪，正在回退"
    result_line 32 "已更新并重启 $version$change"
else
    result_line 32 "已安装 $version$change"
    if (( ! cutover )); then
        result_line 36 "请检查 $conf/config.yml，配置好节点后运行 xrayq start。"
        if [[ -f /etc/XrayR/config.yml ]] && unused_config; then
            result_line 36 '检测到 XrayR 的配置。要沿用它，不用填写新配置，直接运行 sudo bash install.sh --import-config /etc/XrayR。'
        fi
    fi
fi

# Do not touch timers during staging or before the main service passed its
# upgrade checks. Keep a working node if systemd cannot install the timer.
if [[ -z $source_dir ]] && (( ! cutover )) && grep -q '^GeoUpdate:' "$tmp/unpacked/config.yml"; then
    "$manager" geo_schedule apply ||
        result_line 33 '警告：程序已安装，规则库定时器未同步。排查后运行 sudo xrayq geo_schedule apply。' >&2
fi

if (( cutover )); then
    # The files are complete. From here on a failure restores the services, it
    # must not remove the program that may already be serving clients.
    changed=()
    # Handle these here without ignoring them, a child cannot undo that. The
    # switch decides for itself when a lost terminal may still stop it.
    trap : HUP PIPE
    "$manager" migrate ${source_dir:+--asked}
fi
