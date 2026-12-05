# 原生登录跨项目闭环验收

2026-12-05。本轮把生产 `WebsiteAccountsModel` 和 `ClaudeNativeLogin` 接到实际的 Node 官网网关、Python 设备 API、邮件解析和一次性消费事务。原生状态机不再仅面对返回固定字典的 HTTP 替身。

## 实现变化

原生 HTTP 请求从 `BusinessRuntime` 拆为 `Sources/Core/BusinessHTTP.swift`，运行时继续委托该实现。连接仅接受规范的 `http://127.0.0.1:<port>` 源和内部 API 路径；关闭共享 Cookie、凭据存储和缓存，使用临时会话，显式拒绝所有 HTTP 重定向。正式端口仍为 19443，测试通过相同接口使用临时回环端口。成功响应解包和既有错误提示规则保留。

重定向测试让一个回环监听器返回 302 并指向第二个监听器。原生请求被拒绝，第二个监听器收到零请求。这验证设备 Bearer 不会因本机响应而跟随到另一个地址。

## 测试链路

`bash scripts/test-native-authority-chain.sh` 编译原生探针并运行 Python 编排器，已加入 `scripts/test.sh`。

1. 官网测试夹具在临时数据库中建立合成客户、已付款订单、授权、绑定设备和已分配账号。付款状态是夹具，不是真实支付验收。
2. 启动生产 Node `createWebsiteGateway`，只监听临时回环端口；使用权限 0600 的临时官网授权配置，指向同一临时 Python 服务。
3. Swift 原生模型通过生产 HTTP 传输查询账号、开始登录、轮询及取消，实际经过 Node 路由白名单、Python Bearer 鉴权及账号/订单/设备状态复核。
4. 仅替换 IMAP 套接字对象。生产收信函数仍校验 TLS 配置、只读 INBOX、BODY.PEEK、邮件时限、收件人与发件人、官方链接及 Message-ID 摘要；不替换链接解析或交付事务。这个替身不证明真实 TLS 握手或邮箱配置可用。
5. Swift 的防护状态与浏览器/剪贴板动作是内存替身。官网返回真实生成的合成一次性链接，原生最终检查通过后才记录打开动作；没有打开实际浏览器。

32 项检查覆盖正常登录、团队邀请、取消等待、等待中暂停、链接到达时暂停/新增 VPN 冲突、收信期间设备撤销/退款、单次消费、等待表不留邮箱密码/链接/设备令牌、网关无本地授权库，以及原生传输的重定向和地址限制。

取消及等待中暂停：官网等待记录变为 cancelled，不消费邮件。交付后原生发现暂停/冲突：官网已消费邮件，客户端丢弃链接；需重新发起官方登录，不回放旧链接。撤销或退款发生在收信期间：官网再次鉴权拒绝交付，原生清空账号卡片。测试不会把“原生请求打开链接”报告为“Claude 已登录成功”。

## 隔离及证据

- `test-output/native-authority-chain.txt`：专项日志。
- `test-output/native-authority-chain-summary.json`：场景结果，只存判定和计数，不存邮箱地址、设备令牌、邮件正文或链接。
- `test-output/authority-chain-source.json`：客户端和官网相关源码摘要。
- `test-output/authority-chain-build.txt`、`authority-chain-tests.txt`、`authority-chain-qa.txt`：客户端完整验收日志。
- `../澄路官网/test-output/authority-chain-all-python.txt`：官网全量回归日志。
- `test-output/authority-chain-summary.json`：最终结果和验证包校验。

Python 网络连接被测试限制为回环；Node 配置和 Swift 传输仅连接测试回环地址。临时进程、邮箱和数据库在结束后清理。测试不访问真实钥匙串或邮箱、不修改 PF/TUN/DNS/代理/系统时间、不安装或停止实际守护，也不结束真实 Claude 进程。

真实 Mac 网络防护、真实官方邮件和浏览器登录仍未验收；当前没有隔离 Mac 环境。Windows 尚未开始。

## 本轮最终结果

`build.sh`、`test.sh`、`build-qa.sh`、跨项目专项以及官网完整 Python 回归均退出 0。Mac 全量日志含 1034 条原生/集成 PASS（包含新增 32 项链路检查）、29 + 312 项 Node 测试；官网 661 项通过。编译警告为零。两项目跟踪的 358 个源码文件验收前后摘要一致。验证包 84 个业务文件与源码一致，深度严格签名校验通过；临时副本移除签名后的主程序及三个辅助程序与正式构建逐字节相同。未安装验证包。
