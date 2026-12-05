# VPS 入口远程控制闭环

2026-12-05。本轮实现可选的双向 TLS 控制面，将官网 Python 与 Node 本机业务适配器连接到 Ingress 的逐用户开通、短租期续签、计量与撤权；所有执行只在临时目录和回环地址验收。没有购买、部署 VPS 或修改宿主机网络。

## 连接与授权

入口默认仍只有私有 Unix socket。操作员可另行启动 `Ingress/src/cli.mjs remote-control CONFIG`；该进程只代理固定私有目录的 put-user/status/disable，不能执行命令、读取任意文件、修改系统网络或代理任意 URL。

双方验证证书链。控制服务额外固定客户端叶证书 SHA-256；官网/Node 额外固定服务端叶证书 SHA-256 并验证其 SAN 名称。控制网络地址是配置中的 IPv4 字面量，TLS 名称独立配置。远程 TLS 失败不会退回明文、默认 CA、重定向地址或本机 socket。

兼容当前 Python TLS 库：最低 TLS 1.2，ECDHE 与 AES-GCM；Node 支持时也可使用 TLS 1.3。Python 使用显式 `SSLContext(PROTOCOL_TLS_CLIENT)`，不会因 SSLKEYLOGFILE 环境变量生成密钥日志。机制参照 [Python SSLContext 文档](https://docs.python.org/3/library/ssl.html#ssl.SSLContext) 和 [Node TLS 文档](https://nodejs.org/api/tls.html#tlscreateserveroptions-secureconnectionlistener)，实际兼容性由本机交互测试验证。

## 官网及本机网关配置

官网的 `CHENGLU_INGRESS_CONFIG` 可继续使用原 `directory` 同机配置，或使用以下结构。Node `ingress-authority.json` 采用相同 control 字段；两种传输不能同时配置。以下占位值故意不能直接通过校验：

```json
{
  "server": "entry.example.com",
  "port": 18443,
  "tls": true,
  "expectedIPv4": "REPLACE_WITH_VERIFIED_PUBLIC_IPV4",
  "control": {
    "transport": "mtls",
    "host": "REPLACE_WITH_CONTROLLER_IPV4",
    "port": 19444,
    "serverName": "control.example.com",
    "caFile": "/private/control/ca.pem",
    "certFile": "/private/control/client.pem",
    "keyFile": "/private/control/client.key",
    "serverCertificateSHA256": "REPLACE_WITH_64_LOWERCASE_HEX_SERVER_CERTIFICATE_SHA256"
  }
}
```

证书及密钥由可信操作员离线配置，不进入客户配置、诊断、CLI 参数或响应。必须使用专用控制 CA；签发私钥不交给运行服务。网站工作进程和入口控制进程均不需要 root；入口控制进程需与其私有 socket 属于同一个系统用户。真实远程环境建议将管理端口限制在管理网络；本轮只提供未安装的服务模板。

## 生命周期不变式

- 在现有付款、权益和预先确认条款后开通；每位用户独立凭据，继续由入口权威执行限额、限速和连接上限。
- 作业固定控制端点和服务端证书身份。配置变化后标记需人工核验，清除旧回执并停止下发，不迁移已知凭据。
- 远程开通仍须校验 binding/revision/epoch、回执时效和执行条款；入口连通不代表公网 IP 质量或 Claude 可用，不免除原筛选。
- 接入租期不超过 90 秒。控制器不可达时停止续签；旧连接按既定立即断开/宽限处理。停用只有在收到 disabled 且连接数为零的新鲜回执后才算执行完成，方可完成关联撤权退款任务。
- 状态回执标识 `pinned-mutual-tls`，Mac 原生页沿用 15 秒计量时效。未知字段不写入 Node 原始回执，避免意外回显内容进入数据库。
- 操作员证书轮换/撤销需更新控制服务名单并重启该控制进程；不停止用户入口。未实现在线 CA/证书签发系统或多控制器共同管理同一数据库。

## 测试证据

`Ingress/tests/remote-control.test.mjs` 使用临时测试 CA，验证双向 TLS、无证书/未授权证书/错误名称和指纹拒绝、私有文件、受限路由和尺寸、重定向及慢速响应截止、Node 业务开通与撤销、原生控制 CLI。官网 `tests/test_remote_ingress.py` 使用真实回环 TLS 和 TCP，验证付费分配、服务端计量、两用户隔离停用、退款撤权回执、配置变化和敏感信息投影。测试 CA 不安装到系统信任库。

完整结果见 `test-output/remote-ingress-summary.json`。这些证据不证明真实公网部署、运营可用性、IP 信誉、Claude 官方登录或 Mac 特权网络已验收。多入口合并额度、入口→独立固定出口、UDP、告警消息及 Windows 仍在各自待办中。

## 证书轮换与故障恢复边界

客户端控制证书可以先在控制服务加入第二个指纹、重启控制服务，再在既有私有文件路径替换证书/私钥，最后移除旧指纹并再次重启；固定服务端身份不变。不要更改用户入口凭据或共享客户密码。

更换服务端叶证书会改变固定指纹。当前不提供把旧作业静默重绑到新身份的操作：应在旧控制身份仍有效时安排维护，逐用户取消旧作业并取得停止回执，然后更换配置、新建作业和独立接入凭据。配置改动过早或旧身份失联时，旧任务进入人工核验；需要操作员确认旧执行器已停用，不能靠 UI 隐藏或直接改数据库宣称撤权完成。此维护可能中断服务，尚无无感服务端证书迁移功能。

后续已补齐业务请求与对账的调度隔离、最多 6 个用户并发、撤权优先与控制器故障停止派发，见 `ingress-scheduling-20261205.md`。这些是本地隔离证据；尚未证明在真实高延迟或大量用户下能持续满足 90 秒租约续期。正式接入前仍需按实际网络和用户规模做容量验收，不能按本机回环结果承诺线上容量。
