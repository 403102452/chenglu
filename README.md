# 澄路资产归档

这是2026-12-05客户端既定任务完成后的**私有源码压缩包归档**。网页批量目录上传不稳定，本次完整源码保存在ZIP中，未逐文件展开为Git目录；后续代码差异审阅需先解压并导入源码目录。

- [下载完整源码包](chenglu-source-20261205.zip)：592个来源文件＋归档说明，解压保留两个项目相邻结构。
- [资产与完成清单](ASSET_CHECKLIST.html)：12类资产、38组能力，下载HTML后查看。
- [源码逐文件摘要](SOURCE_MANIFEST.json)、[ZIP校验值](SHA256SUMS.txt)、[最终本地测试摘要](LOCAL_VERIFICATION.json)。

| 资产 | ZIP内目录 |
| --- | --- |
| 官网前台、客户中心、管理后台 | chenglu/澄路官网/dist |
| Python服务、订单、邮件、支付、授权 | chenglu/澄路官网 |
| Mac原生客户端、守护、CLI、更新恢复 | chenglu/澄路/Sources |
| Node本机业务服务及内嵌页面 | chenglu/澄路/Business |
| 网络入口、计量、固定上游与中继 | chenglu/澄路/Ingress |
| 账号供给、部署、运维、测试和文档 | 两项目scripts、deploy、ops、Tests/tests、docs |

本轮本地构建和完整回归完成：1257条原生/集成PASS、382项Node测试、50项入口测试；无失败、跳过或编译警告。官网沿用源码哈希未变的749项回归记录。

仍待完成：七类真实Mac故障与网络防泄漏验收、真实线路和公网部署、官方账号邮件及支付退款闭环、正式保障条款、安装包开发者签名公证和客户交付；Windows尚未开始，自营UDP/QUIC与多计量器高可用未实现。

源码包不含真实配置、数据库、私钥、凭据、注册会话、运行日志、旧安装包、可重建的公开IP缓存及Node/Mihomo二进制。运行时和构建前置详见ZIP内README及第三方许可说明。本地代码实现不等于生产上线。

分支安排：archive/20261205保存归档基线；develop用于后续集成；feature/website、feature/macos-client、feature/ingress用于对应模块；main保留建仓初始化内容。本轮未将归档合并至main。
