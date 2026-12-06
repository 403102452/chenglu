# 澄路源码与开发入口

2026-12-07 同步：官网前台、客户中心、管理后台、Python 服务、macOS 客户端、本机业务服务及网络入口共用此仓库。当前客户端版本为 **0.4.3（build 35）**，版本来源为 [release.json](澄路/release.json)。

| 模块 | 最新源码 |
| --- | --- |
| 官网前台、客户中心、管理后台 | [页面及脚本](澄路官网/dist/) |
| 官网与统一账号、授权、分配服务 | [Python 服务](澄路官网/server.py) · [前后台联动说明](澄路官网/前后台联动使用说明.md) |
| macOS 客户端、系统防护后台、更新与恢复 | [Swift 源码](澄路/Sources/) |
| 本机业务、官网网关及登录取件 | [Business](澄路/Business/) |
| 网络入口、中继、控制服务 | [Ingress](澄路/Ingress/) |
| 测试、部署模板、接入说明 | [客户端测试](澄路/Tests/) · [官网测试](澄路官网/tests/) · [部署模板](澄路官网/deploy/) |

保留 `澄路` 与 `澄路官网` 相邻的目录结构，构建及集成测试依赖这些相对路径。

## 本次同步内容

- 防护检查支持按实际证据修复并复测；基础、深度、浏览器、线路四种检查具有不同入口、运行状态和报告说明。
- 线路连通性与出口一致性单独判定，目标网站响应、浏览器验证和 IP 信誉分别展示。
- Claude 桌面登录增加阶段进度、唤醒、授权恢复、邮件取件和超时处理。
- 官网统一管理客户、账号分配及客户端授权；已绑定设备可恢复授权，一码一机的服务端约束保留。
- 简化设置及浏览器保护安装引导；补充相关原生、服务端和集成测试。

源码同步不代表正式上线或全部真实环境验收通过。客户端已在本机构建并安装；当前使用本地临时签名，钥匙串与辅助功能授权可能在更新后再次要求确认。系统防护后台升级、完整防护下的实际网络复测和当前构建的完整 Claude 登录流程仍未全部验收。不得把“可连通”解释成账号安全或第三方平台风控保证。

## 分支

本次同步将 `main`、`develop`、`feature/macos-client`、`feature/website`、`feature/ingress` 更新到同一提交。后续分别用于最新集成快照、集成开发、客户端、官网和入口服务开发。`archive/20261205` 保留历史归档，不随本次更新。

根目录旧的 `CLIENT_RELEASE_0.3.0.json`、`LOCAL_VERIFICATION.json`、`SOURCE_IMPORT_VERIFICATION.json`、压缩包与 `asset-docs` 为历史导入材料；当前同步与验证范围见 [SOURCE_SYNC.json](SOURCE_SYNC.json)，当前文件摘要见 [SOURCE_MANIFEST.json](SOURCE_MANIFEST.json)。历史测试结果不代表本轮重新执行。

## 构建与测试

macOS 客户端需要 macOS 14+、Apple Silicon、Swift 工具链，以及置于 `澄路/Resources/node`、`澄路/Resources/mihomo` 的运行时；Node 版本要求 >=22.13。运行时与第三方许可见 [THIRD_PARTY_NOTICES.md](澄路/THIRD_PARTY_NOTICES.md)。运行 `bash 澄路/scripts/build.sh` 构建；客户分发构建需要稳定代码签名证书，本地临时签名包不可视为已公证发行版。

官网需要 Python 3.9+，接入依赖见 [requirements-integrations.lock.txt](澄路官网/requirements-integrations.lock.txt)。按各模块 README 使用独立测试环境，不使用真实用户数据运行测试。部分 Python/Node 跨语言测试需要先编译相应的 Swift 测试程序。

仓库包含源码、页面资产、测试、配置示例、部署模板和许可证；不包含真实账号、密钥、数据库、运行日志、订阅、客户端安装包或 Node/Mihomo 二进制。文档中的个人邮箱和实际收信域名使用示例值。私有归档不额外授予原创代码开源许可。
