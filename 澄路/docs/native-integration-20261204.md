# macOS 原生整合验证

2026-12-04。整合官网权威配置文件读取、业务中心模式提示和 E9 健康检查；附带此前完成的工单附件校验。新编译4个应用及后台、CLI、更新器，源码构建前后147项输入摘要一致，业务资源逐文件核对。签名为本机临时签名，不是 Apple 公证发行版。

官网配置文件以 O_NOFOLLOW 打开，对同一文件描述符检查文件类型、所有者、权限、硬链接数与大小，限制读取8193字节；Swift和Node约束一致。官网模式只依据网关实际健康响应展示状态，不声称已有真实线路、支付或账号服务。

验证记录：

- `native-integration-core-20261204.txt`：248项核心检查。
- `business-native-integration-20261204.tap`：211项业务检查。首次在Business目录运行时5项跨语言探针因相对路径缺失失败；改在项目根目录重跑，全部通过。
- `native-authority-integration-20261204.txt`：5项网关及12项官网业务检查，包括回环服务、Swift验签、退款撤销、设备隔离及续费。
- `native-integration-ui-20261204.json`：原生单附件完整流程，下载摘要一致；隔离用户后台停止后查询返回113。
- `native-integration-build-20261204.txt` 与 `native-integration-qa-20261204.txt`：编译成功。现存Swift 6迁移警告尚未清零，当前按项目Swift 5配置构建。
- `native-integration-source-20261204.json`：本轮构建输入摘要。

未启用系统防护，未改动本机PF、DNS、IPv6或时区。真实机场、IPv6环境、特权故障恢复和外部服务仍未验收。分片/多附件及官网附件流程未闭合。Windows继续等待macOS真实网络可用性通过。
