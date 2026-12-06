import SwiftUI

@MainActor
final class HelpModel: ObservableObject {
    @Published var catalog: HelpCatalog?
    @Published var savedAt: Date?
    @Published var busy = false
    @Published var detail = "尚未缓存帮助。首次使用请启动本机业务服务并同步。"
    @Published var query = ""
    private var file: URL { Paths.root.appendingPathComponent("published-help.json") }

    private func identity() throws -> (String, String) {
        let runtime = BusinessRuntime.shared
        let data = try Data(contentsOf: runtime.folder.appendingPathComponent("secrets.json"))
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["instanceId"] as? String else {
            throw ChengluError.message("尚未建立本机业务实例，请先到业务中心启动服务。")
        }
        return (id, try runtime.publicKey())
    }

    func load() {
        if BusinessRuntime.shared.websiteManaged {
            catalog = nil
            savedAt = nil
            detail = "官网授权模式：订单、账号领取、退款与售后在官网客户中心处理。"
            return
        }
        do {
            let (id, key) = try identity()
            if let (cache, value) = try HelpCache.load(file, keyPEM: key, instanceID: id) {
                catalog = value
                savedAt = cache.savedAt
                detail = "离线缓存已就绪 · 断网或停止业务后台时仍可查阅。"
            }
        } catch {
            catalog = nil
            savedAt = nil
            detail = "没有可验证的离线帮助：" + error.localizedDescription
        }
    }

    func sync() async {
        if BusinessRuntime.shared.websiteManaged { load(); return }
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let runtime = BusinessRuntime.shared
            await runtime.refresh()
            guard runtime.ready else { throw ChengluError.message("本机业务服务不可用，请启动后重试。") }
            let (id, key) = try identity(), nonce = UUID().uuidString
            let envelope = try JSONDecoder().decode(SignedEnvelope.self, from: await runtime.request("/help", body: ["nonce": nonce]))
            let value = try HelpCatalog.verify(envelope, keyPEM: key, instanceID: id, nonce: nonce, minimumRevision: catalog?.instanceId == id ? catalog!.revision : 0)
            let (currentID, currentKey) = try identity()
            guard currentID == id, currentKey == key else { throw ChengluError.message("同步期间业务实例已改变，请重试。") }
            let cache = HelpCache(envelope: envelope, savedAt: Date())
            try cache.save(file)
            catalog = value
            savedAt = cache.savedAt
            detail = "已同步发布版本 v\(value.revision)，支持断网离线检索。"
        } catch {
            detail = "同步未完成：" + error.localizedDescription + (catalog == nil ? " 尚无离线缓存。" : " 当前展示上次验签缓存。")
        }
    }
}

struct HelpView: View {
    @EnvironmentObject var appModel: AppModel
    @StateObject private var model = HelpModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text("帮助与使用指南")
                            .font(.system(size: 25, weight: .semibold))
                        if let rev = model.catalog?.revision {
                            StatusPill(text: "知识库 v\(rev)", icon: "checkmark.seal", tone: .accent)
                        }
                    }
                    Text(model.detail)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                HStack(spacing: 8) {
                    if model.busy { ProgressView().controlSize(.small) }
                    if !BusinessRuntime.shared.websiteManaged {
                        Button {
                            Task { await model.sync() }
                        } label: {
                            Label("同步最新指南", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(model.busy)
                    }
                }
            }

            if let id=appModel.setupHelpID {
                SurfaceCard(padding:18){
                    VStack(alignment:.leading,spacing:10){
                        Text("当前检查项："+(appModel.diagnostics.first{$0.id==id}?.title ?? id)).font(.headline)
                        Text(appModel.diagnostics.first{$0.id==id}?.detail ?? "").font(.callout).foregroundStyle(.secondary)
                        Text(appModel.diagnostics.first{$0.id==id}.map{SetupGuidance.diagnostic($0).detail} ?? SetupGuidance.diagnostic(id).detail).font(.callout)
                        HStack{
                            if ["E1","E6","E8"].contains(id){Button("打开系统设置"){if let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.systempreferences"){NSWorkspace.shared.open(url)}}}
                            Button("重新检查"){Task{await appModel.diagnose();appModel.navigateSetup(.checks)}}.disabled(appModel.working || appModel.phase.isBusy)
                            Button("返回检查报告"){appModel.navigateSetup(.checks)}
                        }
                    }
                }
            }

            // 常用排障快速指引卡
            HStack(spacing: 12) {
                quickHelpCard(icon: "checklist", title: "首次连接四步走", detail: "输入激活码 → 导入订阅 → 选择固定线路并连接 → 自动检查并按提示处理")
                quickHelpCard(icon: "shield.lefthalf.filled", title: "断网阻断与恢复", detail: "出口不可用时系统防火墙保持阻断防漏；需恢复普通联网可点左下角“恢复网络”")
                quickHelpCard(icon: "bubble.left.and.text.bubble.right", title: "提交工单与售后", detail: "线路不好用可在线路页一键上报，账号售后与订单问题可在业务中心发起工单")
            }

            if BusinessRuntime.shared.websiteManaged {
                SurfaceCard(padding: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("官网授权接入流程说明", systemImage: "globe")
                            .font(.system(size: 14, weight: .semibold))
                        Text("1. 在官网核实付款并领取激活码，在这台 Mac 完成绑定。\n2. 商家配置真实线路后，先做出口检测，再开启系统防护。\n3. 软件、网络和会员分别记录权益；会员退款不会自动撤销软件。\n4. 线路异常可提交反馈，处理记录在官网工单中查看。换机前联系商家轮换旧线路凭据。\n5. 当前正式接入尚未提供独立浏览器检测及自动赔付，不能将本机检查视为实网验收。")
                            .font(.system(size: 13))
                            .lineSpacing(5)
                            .textSelection(.enabled)
                    }
                }
            }

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索常见问题标题或正文关键词…", text: $model.query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("搜索帮助")
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                if let date = model.savedAt {
                    Text("缓存于 " + date.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Style.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Style.separator, lineWidth: 1))

            if let catalog = model.catalog {
                let results = catalog.search(model.query)
                if results.isEmpty {
                    SurfaceCard {
                        Text(catalog.items.isEmpty ? "当前没有已发布的帮助内容。" : "没有找到与“\(model.query)”匹配的帮助内容。")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(spacing: 10) {
                        ForEach(results) { item in
                            SurfaceCard(padding: 16) {
                                DisclosureGroup {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Divider().padding(.top, 6)
                                        Text(verbatim: item.body)
                                            .font(.system(size: 13))
                                            .lineSpacing(4)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text("本机运营管理签名发布 · 版本 v\(item.version)")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "doc.text.magnifyingglass")
                                            .foregroundStyle(Style.accent)
                                        Text(verbatim: item.title)
                                            .font(.system(size: 14, weight: .semibold))
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if !BusinessRuntime.shared.websiteManaged {
                Text("来源：本机业务服务签名发布的帮助目录。正文按纯文本安全展示，链接不自动跳转；管理员可在“业务中心 → 运营管理 → 公告与帮助”编辑。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            model.load()
            await model.sync()
        }
    }

    private func quickHelpCard(icon: String, title: String, detail: String) -> some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label(title, systemImage: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Style.accent)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
