import SwiftUI

struct ManagedNetworkView:View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model:ManagedNetworkModel
    init(dependencies:ManagedNetworkModel.Dependencies){_model=StateObject(wrappedValue:ManagedNetworkModel(dependencies:dependencies))}
    private func bytes(_ value:Int64)->String{ByteCountFormatter.string(fromByteCount:value,countStyle:.decimal)}
    private func limit(_ value:Int64?,unit:String,known:Bool)->String {
        guard let value else{return known ? "不限" : "未约定"}
        return unit=="字节" ? bytes(value) : "\(value) \(unit)"
    }
    private func usageLabel(_ value:String)->String {switch value{case "allowed":return "允许";case "excluded":return "不包含";default:return "未约定"}}
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("自营网络").font(.title2.bold());Spacer()
                Button("刷新"){Task{await model.refresh()}}.disabled(model.loading).accessibilityIdentifier("network-refresh")
                Button("关闭"){model.cancel();dismiss()}.accessibilityIdentifier("network-close")
            }
            Text("本机绑定授权的自营线路、套餐条款与服务端计量。自带订阅单独管理。").foregroundStyle(.secondary)
            Text("当前自营链路只支持 TCP；UDP、QUIC 尚未支持。备用入口须核验同一最终出口，切换会关闭旧连接，不保证现有会话无缝迁移。").font(.caption).foregroundStyle(.secondary)
            if model.loading {ProgressView("正在核验服务端回执…")}
            if !model.issue.isEmpty {Text(model.issue).foregroundStyle(.orange).accessibilityIdentifier("network-issue")}
            if let feed=model.feed {
                if feed.mode=="local-sandbox"{Label("本机测试环境",systemImage:"testtube.2").foregroundStyle(.orange)}
                if feed.items.isEmpty {Text("本机授权暂无自营线路分配。").foregroundStyle(.secondary).accessibilityIdentifier("network-empty")}
                TimelineView(.periodic(from:.now,by:1)) { timeline in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:14) {
                            ForEach(feed.items) {item in
                                let fresh=item.fresh(now:timeline.date,feedExpiresAt:feed.expiresAt)
                                VStack(alignment:.leading,spacing:10) {
                                    HStack{Text(item.name).font(.headline);Spacer();if item.testOnly==true{Text("测试线路").font(.caption).foregroundStyle(.orange)}}
                                    Text(item.title(now:timeline.date,feedExpiresAt:feed.expiresAt)).fontWeight(.semibold).accessibilityIdentifier("network-state-"+item.id)
                                    if let quota=item.quotaMessage(now:timeline.date,feedExpiresAt:feed.expiresAt){Text(quota).foregroundStyle(.orange).accessibilityIdentifier("network-quota-"+item.id)}
                                    if let ip=item.expectedIPv4 {Text("登记出口：\(ip)").font(.callout).foregroundStyle(.secondary)}
                                    if fresh,let usage=item.usage,let connections=item.connections {
                                        Text("\(usage.period) · UTC 自然月").font(.caption).foregroundStyle(.secondary)
                                        Text("上传 \(bytes(usage.uploadBytes)) · 下载 \(bytes(usage.downloadBytes)) · 当前连接 \(connections)").accessibilityIdentifier("network-meter-"+item.id)
                                        if let checked=item.checkedAt {Text("回执时间：\(Date(timeIntervalSince1970:checked/1000).formatted(date:.omitted,time:.standard))").font(.caption).foregroundStyle(.secondary)}
                                    }else{Text("已用流量与连接数：未知").foregroundStyle(.secondary).accessibilityIdentifier("network-unknown-"+item.id)}
                                    VStack(alignment:.leading,spacing:6) {
                                        Text("分段诊断").fontWeight(.semibold)
                                        Text("客户端 → 入口："+(item.diagnostics?.clientEntry.title(now:timeline.date,available:fresh) ?? "未知 · 尚未接入")).accessibilityIdentifier("network-hop-entry-"+item.id)
                                        Text("入口 → 出口："+(item.diagnostics?.entryExit.title(now:timeline.date,available:fresh) ?? "未知 · 尚未接入")).accessibilityIdentifier("network-hop-exit-"+item.id)
                                        Text("出口 → Claude："+(item.diagnostics?.exitTarget.title(now:timeline.date,available:fresh) ?? "未知 · 尚未接入")).accessibilityIdentifier("network-hop-target-"+item.id)
                                        Text("Claude 检查为执行器的独立 HTTPS 探测，不读取对话、不登录账号；90 秒后旧结果失效。").font(.caption).foregroundStyle(.secondary)
                                    }.font(.callout)
                                    Divider()
                                    if let p=item.policy {
                                        let known=p.overage != "unspecified" && p.existingConnections != "unspecified"
                                        Text("月额度：\(limit(p.monthlyBytes,unit:"字节",known:known)) · 速率：\(limit(p.rateMbps,unit:"Mbps",known:known)) · 连接上限：\(limit(p.connections,unit:"个",known:known))")
                                        Text("超额：\(p.overage=="suspend" ? "暂停接入" : p.overage=="notify" ? "继续接入并提醒（系统通知需授权）" : "未约定")")
                                        Text("停用已有连接：\(p.existingConnections=="disconnect" ? "立即断开" : p.existingConnections=="grace" ? "最多宽限 \(p.graceSeconds ?? 0) 秒" : "未约定")")
                                        Text("视频：\(usageLabel(p.video)) · 下载：\(usageLabel(p.downloads))").foregroundStyle(.secondary)
                                    }else{Text("套餐条款尚未接入。").foregroundStyle(.secondary)}
                                    Text("计量仅含入口接受的 TCP 负载，上下行合计；不含 IP/TLS 开销和 UDP。").font(.caption).foregroundStyle(.secondary)
                                }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
                            }
                        }
                    }
                }
            }else if !model.loading && model.issue.isEmpty {Text("尚未读取网络状态。").foregroundStyle(.secondary)}
            Text("分段诊断不能证明公网 IP 信誉、账号登录或设备全机防护；这些项目仍需分别运行安全检查。").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength:0)
        }.padding(24).frame(minWidth:720,idealWidth:820,minHeight:580,idealHeight:720)
        .task {
            await model.refresh()
            while !Task.isCancelled {
                do{try await Task.sleep(nanoseconds:5_000_000_000)}catch{break}
                if !Task.isCancelled{await model.refresh()}
            }
        }.onDisappear{model.cancel()}
    }
}
