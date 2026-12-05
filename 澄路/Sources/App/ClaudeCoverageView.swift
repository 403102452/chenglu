import SwiftUI
import AppKit

private typealias CoverageState<Value> = SwiftUI.State<Value>

private enum CoveragePalette {
    static let accent = Color(nsColor: NSColor(name: NSColor.Name("ChengluCoverageAccent")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.30, green: 0.78, blue: 0.72, alpha: 1.0)
            : NSColor(red: 0.09, green: 0.36, blue: 0.35, alpha: 1.0)
    })
    static let surface = Color(nsColor: NSColor(name: NSColor.Name("ChengluCoverageSurface")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.10, green: 0.14, blue: 0.16, alpha: 1.0)
            : NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    })
    static let border = Color.primary.opacity(0.09)
}

struct ClaudeCoverageView: View {
    @ObservedObject var model: ClaudeCoverageModel
    var embedded: Bool = false
    @Environment(\.dismiss) private var dismiss
    @CoverageState private var selected = ""
    @CoverageState private var accepted = false

    init(model: ClaudeCoverageModel, embedded: Bool = false) {
        self.model = model
        self.embedded = embedded
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text("Claude 保障登记")
                            .font(.system(size: 25, weight: .semibold))
                        if !model.tracking.isEmpty {
                            HStack(spacing: 5) {
                                Circle().fill(CoveragePalette.accent).frame(width: 7, height: 7)
                                Text("正在持续采样")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(CoveragePalette.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(CoveragePalette.accent.opacity(0.12), in: Capsule())
                        }
                    }
                    Text("由本机特权防护状态与出口信誉回执联合采样，经业务服务签名留存。登记用于封号售后核验，不承诺绝对不封号或免审自动赔付。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                HStack(spacing: 8) {
                    Button {
                        Task {
                            accepted = false
                            await model.refresh()
                        }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.busy)
                    .accessibilityIdentifier("coverage-refresh")

                    if !embedded {
                        Button("关闭") { dismiss() }
                            .accessibilityIdentifier("coverage-close")
                    }
                }
            }

            if model.feed?.testOnly == true {
                HStack(spacing: 10) {
                    Image(systemName: "testtube.2")
                        .foregroundStyle(.orange)
                    Text("本机沙箱测试：本机签名与模拟退款，不构成正式保障或真实赔付承诺。")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("coverage-sandbox")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if model.busy {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在核验条款与本机采样窗口…")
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
                        .accessibilityIdentifier("coverage-issue")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Group {
                if embedded {
                    coverageBody
                } else {
                    ScrollView { coverageBody }
                }
            }

            Text("提示：关闭本窗口不会中断后台采样；退出应用、暂停防护、发现网络冲突或更换出口会立即停止续报，恢复后需重新核验。如需提交封号退款申请，可前往“我的账号 → 订单与退款”或“业务中心”处理。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .tint(CoveragePalette.accent)
        .task { await model.refresh() }
        .onChange(of: model.policy?.id) { _, _ in accepted = false }

        if embedded {
            content
        } else {
            content
                .padding(24)
                .frame(minWidth: 740, minHeight: 620)
        }
    }

    private var coverageBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let policy = model.policy {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("当前生效登记条款", systemImage: "checkmark.shield")
                            .font(.system(size: 15, weight: .semibold))
                        Spacer()
                        Text("核算基数：" + (policy.basis == "membership" ? "Claude 会员分项" : "整笔套餐订单"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(CoveragePalette.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(CoveragePalette.accent.opacity(0.12), in: Capsule())
                    }

                    Text(policy.terms)
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    HStack(spacing: 16) {
                        Label("采样间隔：\(policy.sampleSeconds) 秒", systemImage: "waveform.path.ecg")
                        Label("单次窗口上限：\(policy.leaseSeconds) 秒", systemImage: "clock.badge.checkmark")
                        Label("事发剩余有效期核算", systemImage: "scalemass")
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                    Divider().opacity(0.5)

                    Picker("选择登记账号", selection: $selected) {
                        Text("请选择要关联的账号").tag("")
                        ForEach(model.accounts) { a in
                            Text(a.email + " · 订单 " + String(a.orderId.prefix(8))).tag(a.id)
                        }
                    }
                    .accessibilityIdentifier("coverage-account")

                    Toggle("我已阅读并接受此版本条款，允许本机持续上报防护状态、出口摘要及信誉回执关联", isOn: $accepted)
                        .font(.system(size: 12.5))
                        .accessibilityIdentifier("coverage-consent")

                    HStack {
                        Button {
                            guard let a = model.accounts.first(where: { $0.id == selected }) else { return }
                            Task {
                                await model.enroll(account: a, policyID: policy.id, accepted: accepted)
                                accepted = false
                            }
                        } label: {
                            Label("核验并开始登记", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!accepted || selected.isEmpty || model.busy)
                        .accessibilityIdentifier("coverage-enroll")

                        if model.accounts.isEmpty {
                            Text("暂无处于有效期内且可登记的 Claude 会员账号，请先核对订单与账号分配。")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(18)
                .background(CoveragePalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(CoveragePalette.border, lineWidth: 1))
            } else if model.feed?.configuration?.enabled == false {
                HStack(spacing: 12) {
                    Image(systemName: "shield.slash")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                    Text("服务端尚未启用正式保障登记。不会代你接受条款或作出赔付承诺。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("coverage-disabled")
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(CoveragePalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(CoveragePalette.border, lineWidth: 1))
            } else if model.feed != nil {
                Text("条款回执暂不可用，请刷新并检查系统时间。")
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("本机授权的登记记录")
                    .font(.system(size: 15, weight: .semibold))

                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.records) { r in
                            let activeNow = r.current(clock.date) && model.tracking.contains(r.id)
                            HStack(alignment: .center, spacing: 14) {
                                Image(systemName: activeNow ? "dot.radiowaves.left.and.right" : "clock.arrow.circlepath")
                                    .font(.system(size: 18))
                                    .foregroundStyle(activeNow ? CoveragePalette.accent : .secondary)
                                    .frame(width: 34, height: 34)
                                    .background((activeNow ? CoveragePalette.accent : Color.primary).opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("登记编号 " + String(r.id.prefix(8)))
                                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                    Text(label(r, now: clock.date))
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(activeNow ? CoveragePalette.accent : .primary)
                                        .accessibilityIdentifier("coverage-state-" + r.id)
                                    Text("最近有效窗口记录至 " + Date(timeIntervalSince1970: r.recordedUntil / 1000).formatted(date: .abbreviated, time: .standard))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if r.current(clock.date) || model.stopping.contains(r.id) {
                                    Button("停止此登记续报") {
                                        Task { await model.stop(r.id) }
                                    }
                                    .controlSize(.small)
                                    .disabled(model.stopping.contains(r.id))
                                    .accessibilityIdentifier("coverage-stop-" + r.id)
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CoveragePalette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(CoveragePalette.border, lineWidth: 1))
                        }
                    }
                }

                if model.records.isEmpty {
                    Text("暂无可核验的登记记录。开启完整防护并选择有效账号后即可开始采样。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                }
            }
        }
    }

    private func label(_ r: ClaudeCoverageRecord, now: Date) -> String {
        if model.stopping.contains(r.id) { return "本机已停止续报，等待服务端确认" }
        if !r.current(now) { return r.phase == "stopped" ? "已停止续报" : "记录已到期或需要重新核验" }
        if model.unconfirmed.contains(r.id) { return "续报暂未确认，仅保留已记录窗口" }
        return model.tracking.contains(r.id) ? "本机正在采样，服务端已留存当前窗口" : "已有登记，本机未继续采样；可停止后重新登记"
    }
}
