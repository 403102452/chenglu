import SwiftUI

struct FirstUseView: View {
    @EnvironmentObject var model: AppModel
    let finish: (Page?) -> Void

    private var readyCount: Int {
        model.preparationItems.filter { $0.state == .ready || $0.state == .notRequired }.count
    }

    private var totalCount: Int {
        max(1, model.preparationItems.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text("连接准备向导")
                            .font(.system(size: 24, weight: .semibold))
                        StatusPill(
                            text: "\(readyCount) / \(model.preparationItems.count) 项就绪",
                            icon: readyCount == model.preparationItems.count ? "checkmark.circle.fill" : "checklist",
                            tone: readyCount == model.preparationItems.count ? .accent : .caution
                        )
                    }
                    Text("自动检查授权、配置、端口和后台；连接时完成网络配置。可选项不阻止连接，每项都有直接处理入口。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { finish(nil) }
            }

            SurfaceCard(padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("选择你的接入路线")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Picker("使用方式", selection: Binding(
                            get: { model.preparationUsesBusiness ? "managed" : "local" },
                            set: {
                                model.preferences.preparationRoute = $0
                                model.save()
                                Task { await model.refreshPreparation() }
                            }
                        )) {
                            Text("自带订阅 / 节点").tag("local")
                            Text("套餐授权 / 托管出口").tag("managed")
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 260)

                        Button {
                            Task { await model.refreshPreparation() }
                        } label: {
                            Label("刷新", systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .disabled(model.preparationBusy)
                    }

                    ProgressView(value: Double(readyCount), total: Double(totalCount))
                        .tint(Style.accent)
                }
            }

            HStack {
                VStack(alignment:.leading,spacing:4){
                    Text(model.setupDetail).font(.callout).textSelection(.enabled)
                    Text("需要 macOS 确认的权限会显示系统提示；无需自己寻找设置位置。").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.setupBusy ? "检查中…" : "一键检查与准备"){Task{await model.prepareAutomatically()}}
                    .buttonStyle(.borderedProminent).disabled(model.setupBusy || model.working || model.phase.isBusy || model.guardBusy)
            }
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(model.preparationItems) { item in
                        HStack(alignment: .center, spacing: 14) {
                            Image(systemName: symbol(item.state))
                                .foregroundStyle(color(item.state))
                                .font(.system(size: 20))
                                .frame(width: 34, height: 34)
                                .background(color(item.state).opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(item.title)
                                        .font(.system(size: 14, weight: .semibold))
                                    StatusPill(
                                        text: item.state.rawValue,
                                        tone: item.state == .ready ? .accent : item.state == .attention ? .caution : .neutral
                                    )
                                }
                                Text(item.detail)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 10)
                            Button(item.action) { navigate(item.id) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(model.preparationBusy)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Style.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Style.separator, lineWidth: 1))
                    }
                }
            }

            HStack {
                Text("随时可点击主界面右上角“准备清单”重新打开核对。连接就绪不代表全部防泄漏项已实测通过。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            HStack {
                Button("前往业务中心") {
                    model.businessSection = "account"
                    finish(.business)
                }
                Spacer()
                Button("进入主控台") { finish(nil) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(26)
        .frame(width: 780, height: 670)
        .background(Style.background)
        .tint(Style.accent)
        .task {
            await model.refreshPreparation()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                await model.refreshPreparation()
            }
        }
    }

    private func navigate(_ id: String) {
        let destination=SetupGuidance.preparation(id,managed:model.preparationUsesBusiness)
        finish(nil)
        model.navigateSetup(destination)
    }

    private func symbol(_ state: PreparationItem.State) -> String {
        switch state {
        case .ready: return "checkmark.circle.fill"
        case .notRequired: return "minus.circle"
        case .attention: return "exclamationmark.triangle.fill"
        case .unknown: return "questionmark.circle"
        case .pending: return "circle.dotted"
        }
    }

    private func color(_ state: PreparationItem.State) -> Color {
        switch state {
        case .ready: return Style.accent
        case .attention: return Style.caution
        default: return .secondary
        }
    }
}
