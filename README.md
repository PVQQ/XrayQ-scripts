# XrayQ 安装和管理脚本

[全新安装](#全新安装) · [配置示例](config/config.yml) · [Docker Compose](#docker-compose)

这套脚本负责安装和管理 XrayQ。一台 Linux VPS 就能直接连 Xboard 的「节点管理」。安装脚本支持 systemd 和 x86_64、ARM64、s390x 三种架构。

| 这台机器上有什么 | 用哪个入口 |
| --- | --- |
| 还没装节点程序 | [全新安装](#全新安装) |
| 正在用 XrayR，想沿用原配置 | [从 XrayR 迁移](#from-xrayr) |
| 已经在跑 XrayQ | [更新 XrayQ](#更新-xrayq) |
| 想保留旧服务，另开端口测试 | [安装独立测试服务](#安装独立测试服务) |

终端用绿色标记成功、黄色提示注意事项、红色标记错误、青色显示进度。使用 `NO_COLOR=1` 可关闭配色，重定向输出时也会自动关闭。

## 全新安装

**要沿用 XrayR 的配置，请跳过这一节**，直接看[从 XrayR 迁移](#from-xrayr)。

```bash
curl -fsSL --proto "=https" --proto-redir "=https" https://raw.githubusercontent.com/PVQQ/XrayQ-scripts/main/install.sh -o install.sh && sudo bash install.sh
```

脚本从 [XrayQ Releases](https://github.com/PVQQ/XrayQ/releases) 下载对应架构的 ZIP 和校验文件。安装后会设置开机自启，第一次启动需要手动执行。

首次安装会将下载来源保存在 `/usr/local/XrayQ/repository-owner`。自行维护两个仓库时可用 `sudo bash install.sh --owner 组织名` 指定下载来源。

编辑 `/etc/XrayQ/config.yml`。新节点使用 `PanelType: Xboard`，在 `ApiConfig` 里填写 `ApiHost`（面板 HTTPS 根地址）、`ApiKey`（服务器通信密钥）、`NodeID` 和 `NodeType`。使用面板下发的 REALITY 时保留 `EnableREALITY: false` 和 `DisableLocalREALITYConfig: true`。普通 TLS 直连需要在 `CertConfig` 中[配置证书](config/config.yml)。

```bash
sudo xrayq check && sudo xrayq start
sudo xrayq status
```

<a name="from-xrayr"></a>

## 从 XrayR 迁移

```bash
curl -fsSL --proto "=https" --proto-redir "=https" https://raw.githubusercontent.com/PVQQ/XrayQ-scripts/main/install.sh -o install.sh && sudo bash install.sh --import-config /etc/XrayR
```

`--import-config` 一次完成导入、检查和服务切换。成功后无需再运行 `xrayq migrate` 或选择菜单 21。检查没有通过之前不会动 XrayR。切换时现有连接会断开一次。

| 步骤 | 做什么 | 出错时 |
| --- | --- | --- |
| 导入 | 下载并校验最新正式版，复制旧配置到 `/etc/XrayQ/`，改好路径，把 XrayQ 新增的设定连同说明写进 `config.yml` | 停止，不留下文件，XrayR 继续运行 |
| 检查 | 检查配置、路由、证书和本地 REALITY 设置 | 列出要改的地方，XrayR 继续运行 |
| 切换 | 停止 XrayR，启动 XrayQ，等所有节点就绪 | 自动恢复 XrayR 和它的自启 |
| 自启 | 开启 XrayQ 自启，关闭 XrayR 自启 | 同上 |
| 定时任务 | 注释 root crontab 里提到 XrayR 的行，按配置设置规则库更新 | crontab 改不了时同上。规则库计划失败只提示 |

切换途中按 Ctrl-C 会恢复 XrayR。SSH 断开时脚本继续运行，最后要么切换完成，要么恢复 XrayR，不会两个都停或两个都在跑。

出错后按提示修改，重新运行同一条命令。已经导入过的机器会沿用 `/etc/XrayQ/`，直接继续切换。如果 `/etc/XrayR` 里的配置在导入之后又改过，脚本会停下，让你选择重新导入还是沿用。如果之前误做过全新安装、还没填配置，模板会移到 `/etc/XrayQ.unused.*`，不影响导入。

完成后用客户端连一次，等一个上报周期，在面板核对流量和在线 IP。

### 需要留意的地方

- **本地 REALITY。** 节点写了 `EnableREALITY: true` 且没有设置 `DisableLocalREALITYConfig: true` 时，迁移会先停下。XrayR 合并本地和面板的 Short ID、使用面板私钥，XrayQ 优先用本地的值，两边不一致会让客户端全部连不上。把本地 `PrivateKey` 留空并删掉 `ShortIds` 可以沿用面板的值。核对后运行 `sudo xrayq migrate --force`。
- **证书续期。** crontab 原文备份在 `/var/backups/xrayq-crontab.*`。如果被注释的行还负责续证书，脚本会提醒。把其中的 `XrayR restart` 改成 `xrayq restart` 再恢复。放在 `/etc/XrayR` 里的证书会复制一份给 XrayQ，续期程序要改成更新 `/etc/XrayQ` 里的那份。脚本会检查 acme.sh 和 certbot 的设置，发现还指向 XrayR 时列出文件。`/etc/cron.d`、其他用户的 crontab 和 systemd 定时器只提示，不修改。
- **旧目录。** 源路径须为不含空格的绝对路径，里面只能有普通文件和目录。`config.yml` 中以 `File` 或 `Path` 结尾、指向旧目录的常规绝对路径会改到 `/etc/XrayQ/`。相对路径从 `/usr/local/XrayQ` 解析。外部证书和 JSON 里的路径要自己核对。
- **服务名。** 脚本只处理 `XrayR.service`。改过名字的服务要先手动停用。发现不受 systemd 管理的 XrayR 进程（例如 Docker 容器）时，不会开始切换。
- **域名嗅探。** 停止 XrayR 之前会问你。新版菜单提供仅路由、允许改写目标、关闭和保持不变四项。没写过嗅探设置的节点，直接回车沿用 XrayR 的效果。原来写了 `DisableSniffing: true` 的节点单独问，直接回车继续关闭。其余已有 `Sniffing` 段的节点也会问，直接回车保持不变。无人值守时用 `sudo XRAYQ_SNIFFING=xrayr bash install.sh ...` 指定没写过的节点，可填 `route`、`override`、`xrayr`、`web` 或 `off`，其他节点保持不变。
- **回落限速。** 没有设置 `RealityFallbackSpeedLimit` 的节点会补上 `100`，每条未通过认证的 REALITY 回落连接上传、下载各限 100 Kbps。已有的值（包括 `0`）保留。

### 分两步迁移

想先看看导入结果再切换，用 `--import-only`。它只导入和检查，不启动、不停止任何服务。

```bash
sudo bash install.sh --import-only /etc/XrayR
sudo xrayq migrate
```

### 退回 XrayR

XrayR 的程序和配置都保留着。

```bash
sudo systemctl disable --now xrayq && sudo systemctl enable --now XrayR
```

再从 `/var/backups/xrayq-crontab.*` 恢复需要的 crontab 行，运行 `sudo xrayq geo_schedule disable` 停用新的定时器。保留 `/var/lib/xrayq/` 中的状态。若已有待报流量，先按主仓库的 `docs/traffic-journal.md` 核对，避免重复上报。

### 换用 Xboard V2

导入会保留 `PanelType` 和 `NodeID`。建议先用原接口跑稳，再编辑 `/etc/XrayQ/config.yml` 换接口。

| PanelType | 请求路径 | 面板如何区分节点 |
| --- | --- | --- |
| `NewV2board` 或 `V2board` | `/api/v1/server/UniProxy/` | 编号和协议类型 |
| `Xboard` | `/api/v2/server/` | 服务器通信密钥和编号，请求不带 `node_type` |

例如，旧配置里的 VLESS 和 Shadowsocks 都用编号 `1`。V1 可以靠协议区分，V2 发出的两次查询却可能取到同一条节点。部分版本优先匹配 `code`，再匹配 `id`。请给冲突的节点分配能唯一定位的编号，按面板返回的**协议和服务端口**确认对应关系。

检查面板反向代理和防火墙是否允许节点访问同一路径下的 `GET config`、`GET user`、`GET alivelist`、`POST push`、`POST alive`。只放行配置请求，服务仍可能拿不到用户。不要在访问日志中保留带令牌的查询字符串。

旧配置的 `NodeType: V2ray` 配合 `EnableVless: true` 可继续接 UniProxy。启用 `RequireREALITY: true` 前，明确写成 `NodeType: Vless`，确认面板下发 `tls=2` 且已关闭本地覆盖。

## 更新 XrayQ

先备份程序和配置。默认下载已安装通道的最新版本，校验 SHA-256 后安装。服务正在运行时，脚本先用下载的程序检查本机配置，再替换并重启。现有连接会断开。启动检查失败会恢复原文件并尝试重启原程序。停止的服务保持停止。

脚本默认等待 90 秒，用本机控制接口确认同一个进程已完成节点初始化。进程退出、换了 PID 或超时都会触发升级回退。面板响应慢时可以运行 `sudo XRAYQ_READY_TIMEOUT=180 xrayq update` 延长等待时间。也可以单独运行 `sudo xrayq wait_ready`，只检查当前进程，不重启服务。

```bash
sudo xrayq update
sudo xrayq version
```

更新保留已有配置、服务定义和规则库。下载或校验失败时，脚本会停止。XrayQ 会拒绝非空的 `pinnedPeerCertSha256`，详见 [GO-2026-6651](https://pkg.go.dev/vuln/GO-2026-6651)。依赖此字段的服务请使用已修复的内核，保留证书校验。

Linux 上的 Xboard V2 节点默认启用 Vision 离线授权和流量持久化。面板断联后，符合条件的节点最多沿用 12 小时的用户授权，期间可能收不到封禁。未确认的流量自动重试一次，回包丢失可能导致重复扣量。root 服务默认把状态写入 `/var/lib/xrayq/`。

保留节点地址、端口、密钥、Short ID 和 flow 时，原订阅通常可以继续用。不同客户端能否协商混合密钥交换，请看主仓库 `integrations/xboard/vision/README.md` 中的握手对照。

### 切换 main 和 multi

新安装默认选择 main。已有 VPS 先更新管理脚本，再用菜单 26 或命令切换。命令行切换直接执行，运行中的服务会重启，当前连接会中断。建议先在一台测试机验证。

```bash
sudo xrayq update_shell
sudo xrayq switch multi
sudo xrayq version
```

multi 是独立的 Multi-SNI 预发布通道。首次切换会创建带注释的 /etc/XrayQ/multi-sni.yml，不覆盖已有文件。config.yml 只配置 Xboard 父节点。假设父节点 113 已配置 api.push.apple.com，使用 VLESS + TCP Vision + REALITY，额外域名可以这样写。

```yaml
113:
  - www.royalcaribbean.com
  - www.paypal.com
  - gw.api.princess.com
```

文件与主配置放在同一目录，保存会触发重载。每个域名使用自身的 443 端口，域名共用父节点授权和统计。不要填写子节点 ID 或重复父节点域名。先从旧测试配置移除 AdditionalRealityTargets。运行 `sudo xrayq check` 并查看日志。

`sudo xrayq update` 保持当前通道。multi 需要 jq 或 python3，按版本号选择 GitHub 最近 100 条发布中的 Multi-SNI 预发布版。查询失败会中止。也可以指定完整版本，如 `sudo xrayq update v1.1.0-multi.1`。切换前请确认服务使用标准安装路径。

`sudo xrayq switch main` 切回最新正式版。独立文件保留，main 不加载它。切回前请同步调整子节点订阅，避免用户继续使用额外域名。所有共用进程的节点都会重启。

## 日常管理

直接运行 `sudo xrayq` 打开交互菜单。操作结束后按回车返回，输入 `q` 退出。若仍看到旧菜单，先执行 `sudo xrayq update_shell`，再重新打开。更新脚本不会升级主程序。

### 菜单速查

| 编号 | 操作 | 编号 | 操作 |
| --- | --- | --- | --- |
| 0 | 编辑配置 | 13 | 更新管理脚本 |
| 1 | 全新安装 | 14 | 预检配置 |
| 2 | 更新当前通道 | 15 | 更新 GeoIP 和 GeoSite |
| 3 | 卸载 | 16 | 回滚规则库 |
| 4 | 启动 | 17 | 管理 WARP 本机代理 |
| 5 | 停止 | 18 | 补齐配置、选择嗅探方式 |
| 6 | 重启 | 19 | 查看、应用或暂停规则库定时更新 |
| 7 | 查看状态 | 20 | 使用仓库规则库快照 |
| 8 | 跟踪日志 | 21 | 从已导入的 XrayR 配置切换服务 |
| 9 | 启用开机自启 | 22 | 等待服务就绪 |
| 10 | 关闭开机自启 | 23 | 检查 14 天内到期的证书 |
| 11 | 查看下载来源 | 24 | 安装指定版本 |
| 12 | 查看版本 | 25 | 查看命令行帮助 |
| 26 | 切换 main / multi 通道 | | |

**已有节点调整嗅探**　选 18，在对应节点组选择以下操作。回车默认选 4。旧版主程序（含 v1.0.4）仍显示旧菜单，请按选项文字操作。

| 选项 | 效果 |
| --- | --- |
| 1 | 识别 HTTP、TLS、QUIC，仅用于路由，保留原始目的地址 |
| 2 | 识别相同协议，允许按嗅探到的域名改写目标地址（`RouteOnly: false`） |
| 3 | 关闭嗅探 |
| 4 | 保持当前嗅探设置 |

选项 1 和 2 都设置 `MetadataOnly: false`，保留原来的排除规则。选项 1 的配置如下。写入配置可能导致连接重建。

```yaml
      Sniffing:
        DestOverride: [http, tls, quic]
        RouteOnly: true
        MetadataOnly: false
```

**从 XrayR 切换**　菜单 21 对应 `sudo xrayq migrate`。它使用已导入的配置，不会替你导入旧目录。只有先用 `--import-only` 做分步迁移，或需要重试切换时才使用。全新安装、常规升级、调整嗅探均可跳过。

### 常用命令

| 命令 | 用途 |
| --- | --- |
| `sudo XrayQ` | 打开管理菜单 |
| `sudo xrayq status` / `sudo xrayq log` | 查看服务状态或跟踪日志 |
| `sudo xrayq check -c /path/to/candidate.yml` | 在替换主配置前检查副本 |
| `sudo xrayq check --sources` | 查看轮换计划和本机可用的源 IP |
| `sudo xrayq check certs` | 查看文件证书有效期 |
| `sudo xrayq check geodata --dir /etc/XrayQ` | 对比本地规则库与当前程序的快照 |
| `sudo xrayq fill_config` | 把 XrayQ 新增的设定写进现有 `config.yml`。按组询问嗅探方式，节点间留空行，直接回车保持现状，其余取值和实际效果相同 |
| `sudo xrayq migrate` | 仅在分步导入后切换服务，或修复切换失败的问题后重试。日常更新无需执行 |
| `sudo xrayq update_shell` | 只更新管理脚本 |

保存主配置会触发本地检查。只改 `GeoUpdate` 时保留现有连接。其他改动通过检查后服务会重建节点，已有连接会断开。只改 JSON 或令牌文件时，执行 `sudo xrayq check && sudo xrayq restart`。

### 规则库和路由

安装包内置固定快照。Linux 定时更新默认从 [MetaCubeX 官方发布页](https://github.com/MetaCubeX/meta-rules-dat/releases/latest)获取最新文件。

#### 默认每周更新，如何关闭

全新安装或升级 Linux 主服务后，systemd 默认每周日 09:55 UTC（北京时间 17:55）检查一次。可以省略整个 `GeoUpdate` 段。从 XrayR 迁移时，切换成功后自动设置。用 `sudo xrayq geo_schedule status` 查看下次执行时间。

想长期关闭定时更新，在 `/etc/XrayQ/config.yml` 中把 `GeoUpdate` 下的 `Enabled` 改成 `false`。没有这一段时添加下面两行。升级会保留设置，手动更新和回退仍可使用。改回 `true` 后自动恢复。

```yaml
GeoUpdate:
  Enabled: false
```

#### 按当地时间更新

省略 `TimeZone` 时固定用 UTC。要让任务全年都在星期日纽约时间 04:55 执行，在 `/etc/XrayQ/config.yml` 顶层写下面三行就够了。夏令时由系统处理。

```yaml
GeoUpdate:
  Time: "04:55"
  TimeZone: America/New_York
```

北京时间填 `Asia/Shanghai`。用 `timedatectl list-timezones` 查其他地区名。这里不接受 `Local`、`+08:00` 或 `EST`。保存后 systemd 自动同步时间和频率。`status` 通常按服务器本地时区显示，核对时请看时间后面的时区。

#### 完整配置和常用命令

所有节点共用一份配置。已有 `GeoUpdate` 时直接改里面的字段，保留需要的自定义地址。

```yaml
GeoUpdate:
  Enabled: true
  GeoIPURL: https://github.com/MetaCubeX/meta-rules-dat/releases/latest/download/geoip.dat
  GeoSiteURL: https://github.com/MetaCubeX/meta-rules-dat/releases/latest/download/geosite.dat
  # 默认在下载地址后加 .sha256sum。自建镜像另有校验地址时再填下面两项。
  # GeoIPSHA256URL: https://example.org/geoip.dat.sha256sum
  # GeoSiteSHA256URL: https://example.org/geosite.dat.sha256sum
  Frequency: weekly       # daily 每天，weekly 每周，monthly 每月
  Weekday: Sun            # 每周用 Mon 到 Sun
  DayOfMonth: 1           # 每月用 1 到 28
  Time: "09:55"
  TimeZone: UTC           # 例如 America/New_York 或 Asia/Shanghai
```

用 `daily` 每天执行，`weekly` 按星期执行，`monthly` 按每月日期执行。每月限 1 到 28 日，避免短月份跳过任务。自定义源只接受不含凭证、查询参数和片段的 HTTPS 文件地址。每个校验文件只放一行十六进制 SHA-256，可带文件名。更换下载地址后，下次执行会直接读取。

| 操作 | 命令 |
| --- | --- |
| 恢复配置监听并按配置同步计划 | `sudo xrayq geo_schedule apply` |
| 查看下次执行时间 | `sudo xrayq geo_schedule status` |
| 暂停定时器和配置监听 | `sudo xrayq geo_schedule disable` |
| 立即检查更新 | `sudo xrayq update_geo` |
| 换回上一对文件 | `sudo xrayq update_geo rollback` |
| 使用 XrayQ 仓库的快照 | `sudo xrayq update_geo snapshot` |
| 查看配置同步日志 | `sudo journalctl -u xrayq-geo-sync.service -n 30` |
| 查看定时任务日志 | `sudo journalctl -u xrayq-geo.service -n 30` |

`geo_schedule disable` 适合维护时暂停。恢复监听需要运行 `geo_schedule apply` 或重新升级。要跨升级保持关闭，请写入 `Enabled: false`。

启用后错过的任务会在开机时补跑。更新前后都核对摘要，文件未变就跳过。新库通过本机配置检查后，新连接按新规则分流，已建立的连接不重置。热加载失败会恢复原文件，不会重启服务。脚本保留一对备份，回滚后如果想停留在旧版本，请设置 `Enabled: false`。

使用路由 webhook 或外部 MPH 缓存的节点暂不支持热更新。独立的 JSON 修改不会随 Geo 更新生效。

默认 `IPv4_out` 优先解析 IPv4，`IPv6v4_out` 优先解析 IPv6。把自定义规则写在 `route.json` 最后一条通用规则之前。域名嗅探和同步周期见[配置示例](config/config.yml)。

## Docker Compose

编辑 [config/config.yml](config/config.yml)，保留同目录的 JSON 文件。脚本全新安装使用发布包里的模板，Compose 使用这里挂载的配置。容器内没有 systemd，添加 `GeoUpdate` 也不会启用定时器。不要把改过的令牌提交到仓库。

[Compose 文件](docker-compose.yml)使用宿主机网络。默认拉取 `ghcr.io/pvqq/xrayq:latest`。要固定具体版本或镜像摘要，在同目录的 `.env` 里设置 `XRAYQ_IMAGE`。`xrayq-state` 卷保留状态，挂载的 `./config` 中若有同名规则库，会优先于镜像中的 `/usr/local/share/xray/`。

## 安装独立测试服务

要在原节点运行时测试另一个端口，先在面板新建 VLESS + REALITY 节点，只授权给测试组。新节点使用独立的 ID、密钥对和 Short ID。把 `24443` 换成空闲的服务端口。

```bash
curl -fsSL --proto "=https" --proto-redir "=https" https://raw.githubusercontent.com/PVQQ/XrayQ-scripts/main/install-pilot.sh -o install-pilot.sh && sudo bash install-pilot.sh 24443
```

`install-pilot.sh` 下载最新正式版并校验 SHA-256，仅用于首次安装。需要 systemd 249+、curl、unzip、ss 和 Linux 账号管理工具。测试服务使用独立账号，程序装在 `/opt/xrayq-pilot`，状态保存在 `/var/lib/xrayq-pilot`。如果已有状态目录，脚本会停止安装，避免沿用上次测试的授权或待报流量。脚本不改防火墙，不自动启动服务。普通管理菜单仍控制主服务。

在 `/etc/xrayq-pilot/config.yml` 中把占位 ID `0` 换成测试节点编号，填入面板地址和密钥。保留 `RequireREALITY: true`，所有引用文件使用该目录下的绝对路径。也可以用 XrayQ 节点手册的配置生成器准备文件，按「独立服务安装」设置权限。

```bash
sudo -u xrayq-pilot /opt/xrayq-pilot/xrayq check -c /etc/xrayq-pilot/config.yml &&
sudo systemctl start xrayq-pilot
sudo journalctl -u xrayq-pilot -n 80 --no-pager
sudo ss -ltnp
```

首次拉取不符合 REALITY 要求时服务拒绝监听。运行中收到错误配置时保留原监听。`SocketBindAllow` 依赖内核和 cgroup 支持，仍需核对实际端口。验证成功再运行 `sudo systemctl enable xrayq-pilot`。撤回时停止追加订阅，隐藏测试节点、撤销授权，让测试用户刷新订阅，再运行 `sudo systemctl disable --now xrayq-pilot`。

## 使用本机 WARP 代理

默认不安装 WARP。下面的 `connect` 会更改本机 Cloudflare 客户端的模式。已有其他用途时先核对现有配置，撤销旧配置中公开过的共享私钥。

```bash
sudo xrayq warp install
sudo xrayq warp register
sudo xrayq warp connect
sudo xrayq warp status
```

`install` 使用 [Cloudflare 官方 apt 源](https://pkg.cloudflareclient.com/)，支持 Debian 12/13 和 Ubuntu 22.04/24.04/26.04。其他系统请按官方说明安装 warp-cli。`register` 保留已有注册，首次注册按官方客户端提示操作。每台机器单独注册。

`connect` 设置 proxy 模式和端口 40000，再连接 WARP。确认 `127.0.0.1:40000` 可用后，把 [WARP 出站](examples/warp-outbound.json)追加到 `custom_outbound.json`，在路由里把指定公网 TCP 域名交给 `WARP_out`。保留私网拦截，检查配置后重启。脚本不会改写路由。停用时先撤掉相应路由和出口，再运行 `sudo xrayq warp disconnect`。

## 许可

脚本基于 [XrayR](https://github.com/XrayR-project/XrayR) 社区版本，沿用 [Mozilla Public License 2.0](LICENSE)。
