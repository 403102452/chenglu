import SwiftUI
import AppKit

struct WebsiteAccountsView:View {
    let canOpenPlatform:Bool
    let guardStatus:GuardStatus
    let guardStatusReadable:Bool
    @Environment(\.dismiss) private var dismiss
    @StateObject private var accountModel:WebsiteAccountsModel
    init(canOpenPlatform:Bool,guardStatus:GuardStatus,guardStatusReadable:Bool,dependencies:WebsiteAccountsModel.Dependencies) {
        self.canOpenPlatform=canOpenPlatform;self.guardStatus=guardStatus;self.guardStatusReadable=guardStatusReadable
        _accountModel=StateObject(wrappedValue:WebsiteAccountsModel(dependencies:dependencies))
    }
    private var permitted:Bool {canOpenPlatform && guardStatusReadable && ClaudeAccessPolicy.permits(guardStatus,uid:getuid())}
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            HStack {Text("我的账号").font(.title2.bold());Spacer();Button("刷新"){Task{await accountModel.load()}}.accessibilityIdentifier("accounts-refresh").disabled(accountModel.loading || accountModel.progress.waiting);Button("关闭"){accountModel.login.cancel();accountModel.cancelWeb();dismiss()}.accessibilityIdentifier("accounts-close")}
            Text("使用本机绑定授权读取分配账号。登录时邮箱会自动复制；在默认浏览器的官方页面粘贴并点击 Continue，客户端随后自动收取并打开官方登录链接。").foregroundStyle(.secondary)
            if !permitted {Label("请开启完整防护，并退出其他 VPN/代理。暂停、防护异常或状态无法确认时不能登录 Claude。",systemImage:"lock.shield").foregroundStyle(.orange)}
            if accountModel.loading {ProgressView("正在读取账号…")}
            if !accountModel.issue.isEmpty {Text(accountModel.issue).foregroundStyle(.red).accessibilityIdentifier("accounts-issue")}
            ScrollView {
                LazyVStack(alignment:.leading,spacing:14) {
                    ForEach(accountModel.accounts) {account in
                        VStack(alignment:.leading,spacing:10) {
                            HStack{Text(account.label).font(.headline);Spacer();Text(account.available ? account.tier : stateLabel(account.state)).foregroundStyle(account.available ? Color.secondary : Color.orange)}
                            Text(account.email).textSelection(.enabled)
                            if let expiry=account.expiresAt {Text("有效期至 "+Date(timeIntervalSince1970:expiry/1000).formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(.secondary)}
                            HStack {
                                Button("一键登录 Claude"){accountModel.launch(account.id)}.accessibilityIdentifier("account-login-"+account.id).buttonStyle(.borderedProminent)
                                if account.hasInvite {Button("接受团队邀请"){accountModel.launch(account.id,kind:"invite")}.accessibilityIdentifier("account-invite-"+account.id)}
                            }.disabled(!permitted || !account.available || accountModel.progress.waiting)
                        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:12))
                    }
                    if accountModel.accounts.isEmpty && !accountModel.loading {Text("暂无分配给本机授权的 Claude 账号。").foregroundStyle(.secondary).padding(.vertical,24)}
                }
            }
            if !accountModel.progress.message.isEmpty {Text(accountModel.progress.message).font(.callout).accessibilityLabel(accountModel.progress.message)}
            if accountModel.progress.waiting {
                ProgressView(value:Double(accountModel.progress.remaining),total:120).accessibilityLabel("邮件等待剩余 \(accountModel.progress.remaining) 秒")
                HStack{Text("剩余 \(accountModel.progress.remaining) 秒").monospacedDigit();Spacer();Button("取消等待"){accountModel.login.cancel()}.accessibilityIdentifier("accounts-cancel-wait")}
            }
            Divider()
            HStack{Text("官网个人中心").font(.headline);Spacer();Group{Button("续费"){Task{await accountModel.web("renew")}}.accessibilityIdentifier("accounts-renew");Button("工单"){Task{await accountModel.web("tickets")}}.accessibilityIdentifier("accounts-tickets");Button("订单与退款"){Task{await accountModel.web("orders")}}.accessibilityIdentifier("accounts-orders")}.disabled(accountModel.loading || accountModel.openingWeb)}
            HStack {if accountModel.openingWeb{ProgressView().controlSize(.small)};Text(accountModel.webMessage).font(.caption).foregroundStyle(.secondary);Spacer();Button("直接登录客户中心"){accountModel.openCustomerCenterManually()}.accessibilityIdentifier("accounts-manual")}
        }.padding(24).frame(minWidth:720,minHeight:560).task{await accountModel.load()}.onDisappear{accountModel.login.cancel();accountModel.cancelWeb()}.onChange(of:permitted){_,ready in if !ready{accountModel.login.cancel(message:"防护状态发生变化，已停止等待。请恢复完整防护后重试。")}}
    }
    private func stateLabel(_ state:String)->String {switch state{case "expired":return "已到期";case "revoked","quarantine":return "已收回";case "refund_pending":return "退款处理中";case "disabled":return "已停用";default:return "未启用"}}
}
