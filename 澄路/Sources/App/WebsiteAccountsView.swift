import SwiftUI
import AppKit

private enum AccountPalette {
    static let accent = Color(nsColor: NSColor(name: NSColor.Name("ChengluAccountAccent")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.30, green: 0.78, blue: 0.72, alpha: 1.0)
            : NSColor(red: 0.09, green: 0.36, blue: 0.35, alpha: 1.0)
    })
    static let surface = Color(nsColor: NSColor(name: NSColor.Name("ChengluAccountSurface")) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.10, green: 0.14, blue: 0.16, alpha: 1.0)
            : NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    })
    static let border = Color.primary.opacity(0.09)
}

struct WebsiteAccountsView: View {
    let canOpenPlatform: Bool
    let guardStatus: GuardStatus
    let guardStatusReadable: Bool
    var embedded: Bool = false
    @Environment(\.dismiss) private var dismiss
    @StateObject private var accountModel: WebsiteAccountsModel

    init(
        canOpenPlatform: Bool,
        guardStatus: GuardStatus,
        guardStatusReadable: Bool,
        dependencies: WebsiteAccountsModel.Dependencies,
        embedded: Bool = false
    ) {
        self.canOpenPlatform = canOpenPlatform
        self.guardStatus = guardStatus
        self.guardStatusReadable = guardStatusReadable
        self.embedded = embedded
        _accountModel = StateObject(wrappedValue: WebsiteAccountsModel(dependencies: dependencies))
    }

    private var permitted: Bool {
        canOpenPlatform && guardStatusReadable && ClaudeAccessPolicy.permits(guardStatus, uid: getuid())
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text("我的账号")
                            .font(.system(size: 25, weight: .semibold))
                        HStack(spacing: 5) {
                            Circle()
                                .fill(permitted ? AccountPalette.accent : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(permitted ? "防护已就绪 · 允许跳转" : "需开启完整防护")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(permitted ? AccountPalette.accent : Color.orange)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background((permitted ? AccountPalette.accent : Color.orange).opacity(0.12), in: Capsule())
                    }
                    Text("优先打开已安装的 Claude 桌面端，保留现有登录。需要邮件验证时可单独打开网页登录；两个入口的登录状态独立，官方额外验证需由本人完成。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                HStack(spacing: 8) {
                    Button {
                        Task { await accountModel.load() }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .accessibilityIdentifier("accounts-refresh")
                    .disabled(accountModel.loading || accountModel.progress.waiting)

                    if !embedded {
                        Button("关闭") {
                            accountModel.login.cancel()
                            accountModel.cancelLaunch()
                            accountModel.cancelWeb()
                            dismiss()
                        }
                        .accessibilityIdentifier("accounts-close")
                    }
                }
            }

            if !permitted {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("当前防护状态不允许登录 Claude")
                            .font(.system(size: 13, weight: .semibold))
                        Text("请先在概览页开启完整系统防护，并退出其他 VPN 或代理工具。暂停防护、冲突未解除或状态无法确认时，登录入口保持锁定以保护账号安全。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.orange.opacity(0.25), lineWidth: 1))
            }

            if accountModel.loading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(accountModel.progress.message.isEmpty ? "正在同步管理员分配的账号…" : "正在处理账号入口…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if !accountModel.issue.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(accountModel.issue)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("accounts-issue")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if !accountModel.progress.message.isEmpty || accountModel.progress.waiting {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        if accountModel.progress.waiting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "envelope.badge.shield.half.filled")
                                .foregroundStyle(AccountPalette.accent)
                        }
                        if !accountModel.progress.message.isEmpty {
                            Text(accountModel.progress.message)
                                .font(.system(size: 13, weight: .medium))
                                .accessibilityLabel(accountModel.progress.message)
                        }
                    }
                    if accountModel.progress.waiting {
                        ProgressView(value: Double(accountModel.progress.remaining), total: 120)
                            .tint(AccountPalette.accent)
                            .accessibilityLabel("邮件等待剩余 \(accountModel.progress.remaining) 秒")
                        HStack {
                            Text("正在监听官方登录邮件 · 剩余 \(accountModel.progress.remaining) 秒")
                                .font(.system(size: 12, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("取消等待") {
                                accountModel.login.cancel()
                            }
                            .controlSize(.small)
                            .accessibilityIdentifier("accounts-cancel-wait")
                        }
                    }
                }
                .padding(16)
                .background(AccountPalette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AccountPalette.accent.opacity(0.24), lineWidth: 1))
            }

            Group {
                if embedded {
                    accountCards
                } else {
                    ScrollView { accountCards }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("官网个人中心快捷通道")
                            .font(.system(size: 14, weight: .semibold))
                        Text("通过单次免登票据前往官网处理续费、售后工单与订单退款")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        Button("续费") { Task { await accountModel.web("renew") } }
                            .accessibilityIdentifier("accounts-renew")
                        Button("工单") { Task { await accountModel.web("tickets") } }
                            .accessibilityIdentifier("accounts-tickets")
                        Button("订单与退款") { Task { await accountModel.web("orders") } }
                            .accessibilityIdentifier("accounts-orders")
                    }
                    .disabled(accountModel.loading || accountModel.openingWeb)
                }
                Divider().opacity(0.5)
                HStack {
                    if accountModel.openingWeb { ProgressView().controlSize(.small) }
                    Text(accountModel.webMessage.isEmpty ? "如免登票据不可用，可直接打开官网登录页手动进入。" : accountModel.webMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("直接登录客户中心") {
                        accountModel.openCustomerCenterManually()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12, weight: .medium))
                    .accessibilityIdentifier("accounts-manual")
                }
            }
            .padding(18)
            .background(AccountPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AccountPalette.border, lineWidth: 1))
        }
        .tint(AccountPalette.accent)
        .task {
            while !Task.isCancelled {
                if !accountModel.loading && !accountModel.progress.waiting { await accountModel.load() }
                do { try await Task.sleep(nanoseconds:5_000_000_000) } catch { break }
            }
        }
        .onDisappear {
            accountModel.login.cancel()
            accountModel.cancelLaunch()
            accountModel.cancelWeb()
        }
        .onChange(of: permitted) { _, ready in
            if !ready {
                accountModel.cancelLaunch()
                accountModel.login.cancel(message: "防护状态发生变化，已停止等待。请恢复完整防护后重试。")
            }
        }

        if embedded {
            content
        } else {
            content
                .padding(24)
                .frame(minWidth: 740, minHeight: 580)
        }
    }

    private var accountCards: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(accountModel.accounts) { account in
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center) {
                        HStack(spacing: 10) {
                            Image(systemName: account.available ? "person.badge.key.fill" : "person.crop.circle.badge.exclamationmark")
                                .font(.system(size: 18))
                                .foregroundStyle(account.available ? AccountPalette.accent : Color.orange)
                                .frame(width: 36, height: 36)
                                .background((account.available ? AccountPalette.accent : Color.orange).opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.label)
                                    .font(.system(size: 15, weight: .semibold))
                                if let expiry = account.expiresAt {
                                    Text("有效期至 " + Date(timeIntervalSince1970: expiry / 1000).formatted(date: .abbreviated, time: .shortened))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                        Text(account.available ? account.tier : stateLabel(account.state))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(account.available ? AccountPalette.accent : Color.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background((account.available ? AccountPalette.accent : Color.orange).opacity(0.12), in: Capsule())
                    }

                    HStack(spacing: 10) {
                        Text("登录邮箱")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text(account.email)
                            .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(account.email, forType: .string)
                        } label: {
                            Label("复制邮箱", systemImage: "doc.on.doc")
                                .font(.system(size: 11.5))
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    HStack(spacing: 10) {
                        Button {
                            accountModel.launch(account.id)
                        } label: {
                            Label("一键登录 Claude", systemImage: "arrow.up.right.square")
                        }
                        .accessibilityIdentifier("account-login-" + account.id)
                        .buttonStyle(.borderedProminent)

                        Button("网页邮件登录") {
                            accountModel.launch(account.id,preferDesktop:false)
                        }.accessibilityIdentifier("account-web-login-"+account.id)

                        if account.hasInvite {
                            Button {
                                accountModel.launch(account.id, kind: "invite")
                            } label: {
                                Label("接受团队邀请", systemImage: "person.2.badge.key")
                            }
                            .accessibilityIdentifier("account-invite-" + account.id)
                        }
                        Spacer()
                        Text("桌面端优先，保留已有登录")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .disabled(!permitted || !account.available || accountModel.loading || accountModel.progress.waiting)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AccountPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AccountPalette.border, lineWidth: 1))
            }

            if accountModel.accounts.isEmpty && !accountModel.loading {
                VStack(spacing: 12) {
                    Image(systemName: "key.slash")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(AccountPalette.accent)
                    Text("暂无分配给本机授权的 Claude 账号")
                        .font(.system(size: 15, weight: .semibold))
                    Text("如你购买了包含账号交付的套餐，请先确认已完成设备绑定，或在业务中心查看账号分配进度。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .background(AccountPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AccountPalette.border, lineWidth: 1))
            }
        }
    }

    private func stateLabel(_ state: String) -> String {
        switch state {
        case "expired": return "已到期"
        case "revoked", "quarantine": return "已收回"
        case "refund_pending": return "退款处理中"
        case "disabled": return "已停用"
        default: return "未启用"
        }
    }
}
