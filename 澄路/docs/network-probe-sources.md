# 检测端点与证据边界

2026-12-03 核对官方资料：

- Cloudflare测速组件：<https://github.com/cloudflare/speedtest>，公开下载端点`https://speed.cloudflare.com/__down`。澄路仅按用户点击执行一次有上限的5MB下载，不加载该组件的测量上报流程。吞吐量是本次下载字节/耗时，不宣称线路最大带宽。
- ipify公开API：<https://www.ipify.org/>，IPv4使用api.ipify.org，IPv6-only使用api6.ipify.org；后者在没有IPv6联网能力时也会失败。因此失败只记未检测，不能证明系统阻断有效。
- WebRTC官方样例：<https://webrtc.github.io/samples/src/content/peerconnection/trickle-ice/>。srflx为反射候选，relay为中继候选。没有媒体权限时采集范围可能仅一个接口；澄路不索取麦克风/摄像头权限，不把无候选算通过，也不把TURN中继IP不同直接判定为泄漏。

浏览器回传由随机nonce、设备归属、有效期及单次提交约束；结果属于该浏览器的自报测量，不代替系统物理接口抓包。后台只保存本机数据，不上传到原产品。

浏览器策略参考（2026-12-03核对）：
- Chromium WebRtcIPHandling定义：https://chromium.googlesource.com/chromium/src/+/main/components/policy/resources/templates/policy_definitions/WebRtc/WebRtcIPHandling.yaml
- Microsoft Edge WebRtcLocalhostIpHandling及需重启限制：https://learn.microsoft.com/en-us/deployedge/microsoft-edge-policies/WebRtcLocalhostIpHandling
- Chrome macOS通过配置描述文件部署策略：https://support.google.com/chrome/a/answer/9020077?hl=en

实现只生成用户可审阅/移除的策略描述文件，读取强制偏好不能代替浏览器的实际生效与流量实测。

## 开通前连接引导解析

- Cloudflare 官方 JSON DoH 格式：https://developers.cloudflare.com/1.1.1.1/encryption/dns-over-https/make-api-requests/dns-json/
- 仅在开通前阻断中主动开始连接时使用固定 `1.1.1.1:443`，HTTPS校验 `cloudflare-dns.com`，只查询节点的A记录。不跟随重定向，不关闭证书校验，不使用系统代理或curlrc。普通进程不能使用该防火墙例外。
- 响应必须匹配问题名与类型；仅接受匹配CNAME链的IPv4记录，拒绝截断、无关记录、别名循环和过长链。解析仅本次连接使用，未实现DNS响应缓存。
- JSON DoH由提供方定义，官方提示没有统一RFC；未知或变化的字段结构导致解析失败并保持阻断，不能当作任意DNS服务兼容协议。

## 认证 Wi-Fi 的解析分流

- Mihomo 官方 DNS 文档：[DNS configuration](https://wiki.metacubex.one/en/config/dns/)，2026-12-04 核对。`nameserver-policy` 可为指定域名选择解析器，优先于默认 `nameserver`。
- 实现使用当前网络的 IPv4 解析器处理认证期间普通域名，Claude 域名保留代理 DoH。内核 `-t` 与实际回环 DNS 测试分别核验配置可接受和解析/撤回行为；不以文档或回环测试推断真实网关与系统防火墙已验收。

## HTTPS 时间参考与系统校准

- [RFC 9110 Date](https://www.rfc-editor.org/rfc/rfc9110.html#name-date) 定义消息生成时间，不能据此宣称专业授时精度。客户端使用两家运营方的时间区间交叉验证，并计入秒级精度与请求往返误差。
- 固定测量地址为 `https://www.cloudflare.com/cdn-cgi/trace` 与 `https://www.google.com/generate_204`，使用带随机查询参数、禁止缓存的GET，正文丢弃且大小受限。2026-12-04已通过实际HTTPS测量。Cloudflare该地址HEAD返回404，因此不使用HEAD。
- [Apple settimeofday 手册](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/settimeofday.2.html) 描述系统时钟读写接口。实现只在管理员已授权且证据有效时调用，之后读回；不修改时区。普通用户调用被拒绝已测试，管理员真实写入未执行。
