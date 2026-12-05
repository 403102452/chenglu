# Mac 高危确认中的进程复核

2026-12-05。覆盖暂停连接、认证 Wi-Fi、断开防护、彻底退出及网络恢复共同使用的确认弹窗。

## 修正行为

原弹窗只在打开时读取进程；读取失败后仍可点击确认，打开后启动的新进程也不会被纳入退出选择。本轮将实际确认逻辑移到 `Sources/App/NetworkRiskConfirmationModel.swift`，由 `ProcessSettings.swift` 调用。

1. 初次扫描成功前禁用确认。扫描失败明确提示防护保持不变，用户可以刷新重试或取消。
2. 点击确认时重新读取进程。出现新进程、PID 启动身份变化或可执行路径变化时更新列表，保留已明确取消的选择，并要求再次确认；不自动结束未经查看的新进程。
3. 仅向已选择且身份仍可确认的进程请求优雅退出，最多等待 3 秒。身份不明、发送失败或仍在运行时不放行网络操作，不增加强制杀死回退。
4. 退出后再扫描。发现自动重启或新启动的 Claude 进程时再次要求核对；最终扫描失败也不放行。
5. 执行期间禁用重复确认、刷新及分组选择；任务取消不能返回可继续结果。Claude Code 和 Node 版本仍默认不勾选，桌面端和 Cowork 默认勾选。

明确不选择关闭的已识别进程允许保留运行，这是用户在高危提示中的选择。未知安装方式仍提示用户自行退出。最终扫描与后续网络操作并非内核原子事务，因此不能宣称此功能阻止所有任意时刻的新进程启动；暂停期间的 PF 阻断仍独立生效。

## 隔离证据

`Tests/network_risk_confirmation/main.swift` 直接测试生产确认模型，通过注入合成进程列表、退出请求、状态、虚拟时钟和等待实现隔离。31 项检查覆盖默认选择、显式不关闭、扫描失败、PID/路径变化、自动重启、退出超时、未知状态、重复确认与任务取消。不会枚举或结束宿主 Claude 进程，也不会调用网络恢复。

专项日志：`test-output/network-risk-confirmation-targeted.txt`。已加入 `scripts/test.sh`，和已有按进程身份退出的隔离子进程测试共同运行。

构建与全量日志：

- `test-output/network-risk-confirmation-build.txt`
- `test-output/network-risk-confirmation-full-tests.txt`
- `test-output/network-risk-confirmation-qa.txt`
- 最终结果：`test-output/network-risk-confirmation-summary.json`

最终 `build.sh`、`test.sh`、`build-qa.sh` 均退出 0：963 项原生/集成 PASS、Node 29 + 312 项通过且零失败/跳过、8 项官网激活回归通过，Swift 编译警告为零。源码清单前后一致，验证包的 84 个业务文件与源码一致，在临时副本移除签名后，主程序及三个辅助程序与本次正式构建逐字节一致（验证包重签名会改变签名数据）；原验证包深度签名校验通过。

保持 root 守护、签名校验和网络恢复事务不变。本轮不安装验证包、不更改宿主 PF/TUN/DNS/代理，也不实际暂停或退出当前防护。真实 Mac 网络切换、真实 Claude 退出提示及用户拒绝退出的现场验收仍需隔离 Mac 环境；Windows 尚未开始。
