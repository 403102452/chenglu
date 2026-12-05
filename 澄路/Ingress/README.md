# 澄路自营接入执行器 0.1

这是可独立运行的 IPv4 TCP 接入服务，供澄路的多人固定出口模式继续联调。每个用户独立凭据；默认入口与出口部署在同一台服务器，出站绑定指定本地 IPv4；也可显式配置独立的固定 HTTPS 上游出口代理，失败时不回退直连。没有部署 VPS、购买服务或更改这台 Mac 的系统网络。

实现范围：

- HTTP CONNECT over TLS，转发加密应用数据，不解密网站会话。Mihomo 的 HTTP/HTTPS 节点可接入。
- 服务端逐用户鉴权，凭据只保存 scrypt 摘要；错误凭据、停用、到期及额度耗尽拒绝新连接。鉴权计算异步执行，最多4个同时计算，避免同步阻塞全部转发。
- 每用户累计上传+下载额度、聚合速率与连接上限。多个连接不能各自拿一份速率额度。连接名额包含已认证但尚未完成目标握手的连接。
- 停用/到期对已有连接执行立即关闭或明确秒数的宽限；新连接没有宽限。密钥轮换关闭旧会话。空闲连接也由最多250ms一次的后台检查处理；正在传输的连接在转发前复核权限。
- SQLite 持久用量，按 UTC 自然月计量。计量口径为服务端接受并准备转发的 TCP 隧道负载字节，合并上下行；不包含外层 IP/TLS 开销。先持久预留再发送，崩溃可能保守多计已预留未发出的字节，不会通过重启清零配额。配额不足一个分块时拒绝该分块，最多留下不足16KiB的未使用额度。
- `notify` 超额策略继续转发并记录配额到达事件；`suspend` 阻断。业务工作进程收到新鲜、匹配条款的计量回执后，为所属用户生成每个 UTC 月/额度/策略一次的持久提醒。Node 沙箱消息与官网订单历史可查看；Mac 通过签名通知流接收，需用户授权系统通知。未收到执行器回执或通知尚未投递时，不宣称用户已被通知。
- 默认运维使用权限0600的 Unix 套接字；可显式启动独立的双向 TLS 控制进程，不自动开放公网端口。状态回执包含连接数、用量、限制、停用状态和有限诊断，不返回密码、域名、URL、对话内容或用户目标访问凭据。
- 禁止 IPv6 目标及内网/回环/链路本地等特殊目标。DNS 解析后固定连接选中的公网 IPv4，不再次解析域名。单数据库只能启动一个执行器，避免多进程绕过内存连接计数。

## 本机验证

在澄路项目根目录运行：

```sh
Resources/node --test Ingress/tests/*.test.mjs
```

独立源码包可用 Node 22.13+ 执行 `node --test tests/ingress.test.mjs tests/cli.test.mjs`。`core-integration.test.mjs` 还需要项目根目录的 `Resources/mihomo`。TLS 测试需要 OpenSSL；测试证书只信任于该测试请求，不写入系统钥匙串。

测试通过真实回环 TCP/TLS 连接、私有运维接口和独立子进程验证，并启动随包 Mihomo 验证实际互通与撤销后不直连。测试特例只允许回环监听时放行回环目标；CLI 不接受该测试特例。测试结果见交付包 `evidence/ingress-authority.tap`。

## 独立运行与运维

使用已核验的 Node 22.13+。将代码放在 `/opt/chenglu-ingress`，配置放在 `/etc/chenglu-ingress/config.json`，数据放在 `/var/lib/chenglu-ingress`。三个路径分别是程序、配置和持久状态，不能把数据库当临时目录。示例路径和18443端口仅作部署示例，不是套餐限制。

修改 `config.example.json`：

1. `egressIPv4` 必须是这台 VPS 实际拥有的本地 IPv4，不能填0.0.0.0。存在 NAT 时本地地址不等于网站可见地址，仍需澄路实测公网出口并匹配登记 IP。
2. 公网监听必须配置有效 TLS 证书和私钥；客户端证书校验必须开启。私钥及配置仅允许运行账户读取。
3. 服务运行账户需拥有状态目录；其他用户不能写该目录。密钥文件与数据库不得放进网站目录或客户端包。
4. 使用 `chenglu-ingress.service` 前按实际 Node 路径、运行账户和目录调整。此处提供模板，没有运行安装命令、开启服务或修改安全组。

启动命令：

```sh
node /opt/chenglu-ingress/src/cli.mjs serve /etc/chenglu-ingress/config.json
```

创建/更新用户从标准输入传入 JSON，不把密码放进命令行参数。字段为 `username`（不含邮箱的内部标识）、`password`（24–256字符的独立随机密钥）、`enabled`、`expires`（毫秒时间戳或null）、`expectedRevision`和 `policy`。新用户expectedRevision为0；更新必须使用status回执中的当前revision。停用会推进版本，迟到的旧开通请求不能重新激活用户。更新时不传password就保留原凭据；传入新password会轮换并关闭旧连接。完整用户配置及密钥由操作员安全生成和保存，不能复制别人的长期密码。

`policy` 支持 `monthlyBytes`、`rateMbps`、`connections`（正整数或null表示服务端不限），`overage`（suspend/notify），`existingConnections`（disconnect/grace）及 `graceSeconds`。这些是执行条款，商业后台“未约定”的值不能直接当成已确认套餐；接入适配器必须明确映射。用途分类、视频与文件下载不做内容识别，不在此处默认禁止。

```sh
node /opt/chenglu-ingress/src/cli.mjs put-user /var/lib/chenglu-ingress < /private/path/user.json
node /opt/chenglu-ingress/src/cli.mjs status /var/lib/chenglu-ingress USER_ID
node /opt/chenglu-ingress/src/cli.mjs disable /var/lib/chenglu-ingress USER_ID
```

命令必须由拥有控制套接字权限的运行账户或管理员执行。停用回执中的`connections`仍大于0表示宽限或待关闭，不能提前对用户宣告全部断开。直接修改数据库不是受支持的日常操作。

服务正常退出会释放锁。强制结束或崩溃后保留锁，防止误启动多个执行器；确认旧进程不存在后才执行：

```sh
node /opt/chenglu-ingress/src/cli.mjs recover-lock /var/lib/chenglu-ingress
```

该命令通过操作系统检查记录进程，不会终止进程。PID仍存在时拒绝清理；无法确认的锁由操作员检查。systemd自动重启遇到残留锁也会失败关闭，不会偷偷重置用户用量。生产的高可用自动恢复仍需进一步实现和验收。

## 尚未完成的联通和验收

商业后台已实现同机私有套接字及可选的双向 TLS 联通：独立凭据、开通/续费/退款/停用、版本回执、加密任务重试、短租期与计量状态同步。业务绑定字段binding不可更换，不应手动覆盖业务管理的用户。官网与 Node 已完成临时证书、实际执行器和回环 TCP 联测；真实跨机器部署、公网出口和长期运行仍未验收，不能据此宣称生产已保护。

当前只有TCP，无UDP/QUIC转发；客户端必须保持不支持的流量失败关闭。已支持入口→固定 HTTPS 上游→目标的 TCP 转发，并用实际 Mihomo 与回环 TLS 验证。多入口汇总额度、远程节点部署、DNS/UDP 全链路实测和长期压力测试尚未完成。`entryExit` 区分同机拓扑、固定上游隧道建立、连接/TLS/握手失败及超时；成功建立隧道不证明公网出口 IP，仍需独立核验。

Mac 特权 PF/TUN/IPv6、真实 IPQS、商户支付与退款、Claude官方登录以及 Windows 验收状态未改变。不能据此承诺不封号。

实现采用 Node 官方 [CONNECT事件](https://nodejs.org/download/release/latest-jod/docs/api/http.html#event-connect) 和 [TLS接口](https://nodejs.org/api/tls.html)，验证结论以本项目测试记录为准。

## 可选远程控制

运行 `node src/cli.mjs remote-control /private/path/remote-control.json` 启动独立控制进程，使用 `remote-control.example.json` 模板。模板默认仅监听回环，指纹占位值故意无效。操作员需提供独立控制 CA、带 serverAuth/SAN 的服务器证书、带 clientAuth 的官网客户端证书。CA 签发私钥不部署到运行服务，运维证书不交给终端客户。

配置、CA、叶证书及私钥须归运行用户所有、权限0600、无符号/硬链接。状态目录须0700，socket须0600。控制进程与入口由同一非 root 用户运行；独立部署使用独立目录与控制身份。

控制面只接受 `POST /control` 的 put-user/status/disable；服务端核对客户端证书链和固定叶证书 SHA-256 名单，最多两个指纹用于轮换。客户端核对服务端证书链、名称与固定指纹。固定 IPv4 连接，无明文、重定向或本机 socket 回退。最低 TLS1.2，限定 ECDHE/AES-GCM；支持时可协商 TLS1.3。请求/响应上限8KiB/64KiB，客户端总截止5秒，服务端最多8个活动请求和32个连接。

`chenglu-ingress-control.service` 仅为未安装的 systemd 模板。公开绑定、安全组及管理网络由操作员另行配置；本次没有部署或开放端口。撤销操作员证书须更新名单并重启控制进程，关闭旧控制连接；用户入口不因此停止。已经执行的请求不能撤回，原有用户租期及存量连接条款继续生效。

官网配置、配置变更时的凭据迁移限制和验收证据见 `../docs/remote-ingress-control-20261205.md`。仓库内远程适配测试依赖 Business 和官网测试环境；VPS 上的入口源码不依赖它们。

## 可选 Claude 分段诊断

在入口 `serve` 配置中设置 `"diagnostics": true`，启用执行器级、无用户凭据的固定 `https://claude.ai/login` HEAD 探测。默认关闭；未启用或无近期证据时明确显示未知。CLI 不允许配置任意目标 URL、端口、CA 或测试回环特例。

每 60 秒最多一次，单次总截止 4 秒，单任务去重；解析并固定连接公网 IPv4，出站绑定 `egressIPv4`，校验系统信任的 TLS 证书及 `claude.ai` 主机名。拒绝 IPv6/私网目标，不跟随重定向，不携带 Cookie、Authorization、邮箱或账号凭据，不保存响应头、正文或错误详情；关闭入口会取消探测。探测不计入任何用户的转发流量额度。

状态经原有私有控制通道、业务端字段投影、设备专属签名回执传入 Mac 原生“自营网络”页。入口观测仅说明该用户最近建立过代理连接；入口到出口区分同机模式与固定上游模式；固定上游的连通/TLS/握手结果、出口到 Claude 的 DNS、TCP、TLS、HTTP 响应及超时分别显示。固定上游不可用时目标探测标为未完成，不回退到入口直连。目标 401/403/429 表示 HTTP 拒绝或限流，2xx/3xx 也不保证账号可登录。探测证据 90 秒失效，控制回执超过 15 秒则整组展示未知；这些诊断不改变授权、自动切出口或触发退款。

本地回环 HTTPS 替身验证记录见 `../docs/network-diagnostics-20261205.md`。没有实际请求 Claude 或部署到 VPS。

## 可选独立固定出口

主配置省略 `upstream` 时保留原来的同机出站。要改用独立出口，在 `serve` 配置中加入以下对象（占位值不可直接启动）：

```json
{
  "upstream": {
    "host": "REPLACE_WITH_FIXED_PROXY_IPV4",
    "port": 443,
    "servername": "proxy.example.invalid",
    "credentialsFile": "/etc/chenglu-ingress/upstream-credentials.json"
  }
}
```

`host` 是固定代理的公网 IPv4，`servername` 是证书中的 DNS 名称；只支持经校验的 HTTPS CONNECT，不支持明文代理、跳转、PAC 或 DNS 自动换入口。可额外指定 `caFile` 以信任独立 CA；仅当前进程使用，不写入操作系统信任库。凭据文件为只含 `username` 和 `password` 的 JSON，必须是当前运行用户所有、0600、非符号/硬链接的普通文件。凭据不放命令行、不交给客户端、不出现在控制回执或事件中。CA 文件适用相同文件边界。

这里的 `egressIPv4` 仍是**入口主机本地绑定地址**，用于建立到上游的 IPv4 TLS 连接；不能填写上游服务器的远端 IP。业务配置中的 `expectedIPv4` 则必须是目标网站实际看到的固定公网出口，两者不可混用。配置修改需要重启入口，不自动切换到另一个出口；已有连接随入口停止关闭。

所有经鉴权的用户隧道和可选 Claude 诊断均使用这一个固定上游。目标在入口解析为允许的公网 IPv4，再以该字面地址建立 CONNECT，不能让上游重新解析或选择 IPv6。上游 407、302、5xx、证书不符、超时、关闭均失败关闭。TLS 校验证书链与指定名称，响应头上限 4KiB，握手最多 8 秒；诊断使用更短的总截止。不会跟随上游 Location，不会把上游认证头传到目标应用连接。

用户凭据仍在执行器分别校验、计量和撤销，共用的是运营方到固定出口的独立凭据。停用一个客户不要求轮换上游密码，其他客户的连接不受影响。上游凭据仅由执行器持有；不能给客户提供同一上游长密码来绕过执行器。当前每个计量数据库只能有一个执行器。多个公共入口可按下节共享这一个执行器；多个独立计量执行器之间的额度协调与高可用尚未实现。

本地链式转发、撤权竞态、Mihomo 互通及分段诊断证据见 `../docs/fixed-upstream-20261205.md`。尚未连接真实上游或 VPS，不据此承诺公网出口质量与可用性。

## 多个入口共用一个计量执行器

`entry-relay` 是只转发 TLS 字节的 IPv4 TCP 中继。它不终止 TLS、不接收用户密码、不解析 CONNECT 目标、不计量用户额度。所有入口必须指向**同一个**已有 Ingress 执行器；TLS 证书、逐用户鉴权、用量、聚合速率、连接数和撤权仍由该执行器统一处理。已有“单数据库、单执行器”锁继续保留，不能通过启动两个独立执行器复制一份额度。

按实际地址修改 `entry-relay.example.json`，配置为运行用户所有的私有普通文件（0600，无符号/硬链接）。入口只接受 TLS 握手记录前缀，固定连接 `backendIPv4:backendPort`；不进行 DNS 解析，不接受客户端指定上游或直连回退。连接数、首段超时、后端连接超时、空闲超时均有上下界；流转发使用背压。无业务负载/凭据日志，不生成用户流量账单。

```sh
node /opt/chenglu-ingress/src/cli.mjs relay /etc/chenglu-ingress/entry-relay.json
```

`chenglu-entry-relay.service` 是未安装的非 root systemd 模板；示例端口为非特权端口。需操作员配置运行账户、Node 路径和到固定执行器的连接权限。执行器必须启用 TLS；客户端始终验证执行器证书及共同的 `sni`，中继无需证书私钥。后端若没有 TLS 或证书不符，客户端应连接失败，不得通过 `skip-cert-verify` 放宽。

Node 与官网私有执行器配置均可在现有主入口的 `server` / `port` 之外加入 `entries`（1–4 个备用入口）。多入口时必须同时设置 `tls: true` 与共同证书域名 `sni`。所有节点在同一个出口分组中使用该用户同一份独立凭据，其他用户仍有不同凭据；只产生一条开通任务及一份权益。端口/域名、数量和去重检查拒绝不确定配置；入口变更影响配置指纹，已有开通任务进入人工核对，不静默迁移。

```json
{
  "server": "entry-a.example.invalid",
  "port": 18443,
  "tls": true,
  "sni": "executor.example.invalid",
  "entries": [{"server": "entry-b.example.invalid", "port": 18443}]
}
```

以上只是需合并到现有 `directory` 或 `control`、`expectedIPv4` 配置中的片段，不可单独启动。证书域名与入口域名可不同，但证书必须覆盖共同 `sni`；各入口必须转发到同一个执行器及固定出口。此方案提供入口路径冗余，**没有计量执行器高可用**；执行器故障时所有入口关闭，不能回退用户本地直连。空闲超时会结束闲置 TCP 会话，后续请求需重连。尚无 UDP/QUIC、真实跨机部署或公网容量验收。完整证据和待验收项见 `../docs/multi-entry-20261205.md`。
