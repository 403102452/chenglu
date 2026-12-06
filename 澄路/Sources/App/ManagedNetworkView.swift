import SwiftUI
import AppKit

private enum NetworkPalette {
    static let accent = Color(nsColor: NSColor(name: NSColor.Name("ChengluNetworkAccent")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.30, green: 0.78, blue: 0.72, alpha: 1.0)
            : NSColor(red: 0.09, green: 0.36, blue: 0.35, alpha: 1.0)
    })
    static let surface = Color(nsColor: NSColor(name: NSColor.Name("ChengluNetworkSurface")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.10, green: 0.14, blue: 0.16, alpha: 1.0)
            : NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    })
    static let border = Color.primary.opacity(0.09)
}

struct ManagedNetworkView: View {
    var embedded: Bool = false
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ManagedNetworkModel

    init(dependencies: ManagedNetworkModel.Dependencies, embedded: Bool = false) {
        self.embedded = embedded
        _model = StateObject(wrappedValue: ManagedNetworkModel(dependencies: dependencies))
    }

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
    }

    private func limit(_ value: Int64?, unit: String, known: Bool) -> String {
        guard let value else { return known ? "不限" : "未约定" }
        return unit == "字节" ? bytes(value) : "\(value) \(unit)"
    }

    private func usageLabel(_ value: String) -> String {
        switch value {
        case "allowed": return "允许"
        case "excluded": return "不包含"
        default: return "未约定"
        }
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("自营网络（商家托管线路）")
                        .font(.system(size: 25, weight: .semibold))
                    Text("这里查看商家为套餐分配的入口、出口、流量和连接状态。自己导入的订阅请到“配置／线路”管理，无需开通本模块。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                HStack(spacing: 8) {
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.loading)
                    .accessibilityIdentifier("network-refresh")

                    if !embedded {
                        Button("关闭") {
                            model.cancel()
                            dismiss()
                        }
                        .accessibilityIdentifier("network-close")
                    }
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text("当前自营链路仅承载 TCP 流量（UDP / QUIC 尚未支持）。备用入口须核验同一最终出口 IP，切换会关闭旧连接。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            if model.loading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在核验服务端签名回执…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
            }

            if !model.issue.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(model.issue)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("network-issue")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let feed = model.feed {
                if feed.mode == "local-sandbox" {
                    Label("本机沙箱测试环境 · 计量与探测来自本机隔离执行器", systemImage: "testtube.2")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.10), in: Capsule())
                }
                if feed.items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .font(.system(size: 32, weight: .light))
                            .foregroundStyle(NetworkPalette.accent)
                        Text("本机授权暂无自营线路分配。")
                            .font(.system(size: 14, weight: .semibold))
                            .accessibilityIdentifier("network-empty")
                        Text("完成购买或由管理员分配专属出口后，点击“业务中心 → 同步已绑定设备的出口”即可加载。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .background(NetworkPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(NetworkPalette.border, lineWidth: 1))
                } else {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        Group {
                            if embedded {
                                feedList(feed: feed, now: timeline.date)
                            } else {
                                ScrollView { feedList(feed: feed, now: timeline.date) }
                            }
                        }
                    }
                }
            } else if !model.loading && model.issue.isEmpty {
                Text("尚未读取网络状态。")
                    .foregroundStyle(.secondary)
            }

            Text("注：分段诊断仅反映链路转发与独立 HTTPS 探测结果，不能替代公网 IP 信誉或本机全流量防泄漏检查；请结合“安全检查”页综合确认。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if !embedded { Spacer(minLength: 0) }
        }
        .tint(NetworkPalette.accent)
        .task {
            await model.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
                if !Task.isCancelled { await model.refresh() }
            }
        }
        .onDisappear { model.cancel() }

        if embedded {
            content
        } else {
            content
                .padding(24)
                .frame(minWidth: 740, idealWidth: 840, minHeight: 580, idealHeight: 720)
        }
    }

    private func feedList(feed: NetworkStatusFeed, now: Date) -> some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            ForEach(feed.items) { item in
                let fresh = item.fresh(now: now, feedExpiresAt: feed.expiresAt)
                let stateText = item.title(now: now, feedExpiresAt: feed.expiresAt)
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center) {
                        HStack(spacing: 10) {
                            Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                                .font(.system(size: 18))
                                .foregroundStyle(fresh ? NetworkPalette.accent : .secondary)
                                .frame(width: 36, height: 36)
                                .background(NetworkPalette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(item.name)
                                        .font(.system(size: 16, weight: .semibold))
                                    if item.testOnly == true {
                                        Text("测试线路")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Color.orange.opacity(0.12), in: Capsule())
                                    }
                                }
                                if let ip = item.expectedIPv4 {
                                    Text("登记固定出口：\(ip)")
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                        Text(stateText)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(stateText.contains("未知") || stateText.contains("待确认") ? Color.orange : NetworkPalette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background((stateText.contains("未知") || stateText.contains("待确认") ? Color.orange : NetworkPalette.accent).opacity(0.12), in: Capsule())
                            .accessibilityIdentifier("network-state-" + item.id)
                    }

                    if let quota = item.quotaMessage(now: now, feedExpiresAt: feed.expiresAt) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(.orange)
                            Text(quota)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.orange)
                                .accessibilityIdentifier("network-quota-" + item.id)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    // 实时计量区
                    VStack(alignment: .leading, spacing: 8) {
                        if fresh, let usage = item.usage, let connections = item.connections {
                            let usedTotal = usage.uploadBytes + usage.downloadBytes
                            HStack {
                                Text("服务端实时计量 · \(usage.period) UTC 自然月")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if let checked = item.checkedAt {
                                    Text("回执时间：" + Date(timeIntervalSince1970: checked / 1000).formatted(date: .omitted, time: .standard))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text("上传 \(bytes(usage.uploadBytes)) · 下载 \(bytes(usage.downloadBytes)) · 当前连接 \(connections)")
                                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .accessibilityIdentifier("network-meter-" + item.id)
                            if let cap = item.policy?.monthlyBytes, cap > 0 {
                                ProgressView(value: min(Double(usedTotal), Double(cap)), total: Double(cap))
                                    .tint(Double(usedTotal) / Double(cap) > 0.85 ? .orange : NetworkPalette.accent)
                            }
                        } else {
                            Text("已用流量与连接数：未知")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("network-unknown-" + item.id)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    // 三段式链路诊断
                    VStack(alignment: .leading, spacing: 8) {
                        Text("三段式链路探测")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            hopRow(
                                label: "客户端 → 入口：" + (item.diagnostics?.clientEntry.title(now: now, available: fresh) ?? "未知 · 尚未接入"),
                                id: "network-hop-entry-" + item.id
                            )
                            hopRow(
                                label: "入口 → 出口：" + (item.diagnostics?.entryExit.title(now: now, available: fresh) ?? "未知 · 尚未接入"),
                                id: "network-hop-exit-" + item.id
                            )
                            hopRow(
                                label: "出口 → Claude：" + (item.diagnostics?.exitTarget.title(now: now, available: fresh) ?? "未知 · 尚未接入"),
                                id: "network-hop-target-" + item.id
                            )
                        }
                        Text("Claude 探测为执行器发起的独立 HTTPS 握手检查，不读取对话或登录凭据；超过 90 秒自动标为过期。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Divider().opacity(0.5)

                    if let p = item.policy {
                        let known = p.overage != "unspecified" && p.existingConnections != "unspecified"
                        VStack(alignment: .leading, spacing: 5) {
                            Text("套餐条款与限额")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text("月额度：\(limit(p.monthlyBytes, unit: "字节", known: known)) · 速率上限：\(limit(p.rateMbps, unit: "Mbps", known: known)) · 并发连接：\(limit(p.connections, unit: "个", known: known))")
                                .font(.system(size: 12))
                            Text("超额策略：\(p.overage == "suspend" ? "暂停接入" : p.overage == "notify" ? "继续接入并提醒（系统通知需授权）" : "未约定") · 停用已有连接：\(p.existingConnections == "disconnect" ? "立即断开" : p.existingConnections == "grace" ? "最多宽限 \(p.graceSeconds ?? 0) 秒" : "未约定")")
                                .font(.system(size: 12))
                            Text("视频流媒体：\(usageLabel(p.video)) · 大文件下载：\(usageLabel(p.downloads)) · 仅统计入口 TCP 净荷（不含 IP/TLS 头部开销）")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("套餐条款尚未接入。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NetworkPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(NetworkPalette.border, lineWidth: 1))
            }
        }
    }

    private func hopRow(label: String, id: String) -> some View {
        let isUnknown = label.contains("未知")
        let isProblem = label.contains("失败") || label.contains("异常") || label.contains("断开")
        return HStack(spacing: 8) {
            Circle()
                .fill(isProblem ? Color.red : isUnknown ? Color.secondary.opacity(0.5) : NetworkPalette.accent)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 12.5, design: .monospaced))
                .accessibilityIdentifier(id)
        }
    }
}
