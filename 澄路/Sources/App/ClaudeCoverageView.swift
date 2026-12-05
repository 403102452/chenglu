import SwiftUI
private typealias CoverageState<Value> = SwiftUI.State<Value>

struct ClaudeCoverageView:View {
    @ObservedObject var model:ClaudeCoverageModel
    @Environment(\.dismiss) private var dismiss
    @CoverageState private var selected=""
    @CoverageState private var accepted=false
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {Text("Claude 保障登记").font(.title2.bold());Spacer();Button("刷新"){Task{accepted=false;await model.refresh()}}.disabled(model.busy).accessibilityIdentifier("coverage-refresh");Button("关闭"){dismiss()}.accessibilityIdentifier("coverage-close")}
            Text("登记记录来自本机防护采样，由当前业务服务签名留存。它不代表不会封号或自动获赔，退款仍须人工审核。").foregroundStyle(.secondary)
            if model.feed?.testOnly==true {Text("本机沙箱测试：本机签名与模拟退款，不构成正式保障或真实赔付承诺。").foregroundStyle(.orange).accessibilityIdentifier("coverage-sandbox")}
            if model.busy {ProgressView("正在核验…")}
            if !model.issue.isEmpty {Text(model.issue).foregroundStyle(.orange).accessibilityIdentifier("coverage-issue")}
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    if let policy=model.policy {
                        VStack(alignment:.leading,spacing:12) {
                            Text("当前登记条款").font(.headline)
                            Text(policy.terms).textSelection(.enabled)
                            Text("每 \(policy.sampleSeconds) 秒采样，每次最多登记 \(policy.leaseSeconds) 秒；暂停或失联停止续报，已授予的短窗口保留，离线时段不补记。").font(.callout)
                            Text("退款基数："+(policy.basis=="membership" ? "Claude 会员分项":"整笔套餐订单")+"。按事发时剩余有效期核算，须核验真实封号和保障条件。").font(.callout)
                            Picker("登记账号",selection:$selected) {
                                Text("请选择").tag("")
                                ForEach(model.accounts){a in Text(a.email+" · "+String(a.orderId.prefix(8))).tag(a.id)}
                            }.accessibilityIdentifier("coverage-account")
                            Toggle("我已阅读并接受此版本条款，允许本机持续上报防护状态、出口摘要及信誉回执关联",isOn:$accepted).accessibilityIdentifier("coverage-consent")
                            Button("核验并开始登记") {
                                guard let a=model.accounts.first(where:{$0.id==selected}) else{return}
                                Task{await model.enroll(account:a,policyID:policy.id,accepted:accepted);accepted=false}
                            }.buttonStyle(.borderedProminent).disabled(!accepted || selected.isEmpty || model.busy).accessibilityIdentifier("coverage-enroll")
                            if model.accounts.isEmpty {Text("暂无处于有效期且可登记的 Claude 会员账号，请先核对订单与账号分配。").foregroundStyle(.secondary)}
                        }.padding().background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:12))
                    }else if model.feed?.configuration?.enabled==false {
                        Text("服务端尚未启用正式保障登记。不会代你接受条款或作出赔付承诺。").accessibilityIdentifier("coverage-disabled")
                    }else if model.feed != nil {Text("条款回执暂不可用，请刷新并检查系统时间。").foregroundStyle(.orange)}
                    Text("本机授权的登记记录").font(.headline)
                    TimelineView(.periodic(from:.now,by:1)) {clock in
                        VStack(alignment:.leading,spacing:12) {
                            ForEach(model.records){r in
                                VStack(alignment:.leading,spacing:8) {
                                    Text("登记 "+String(r.id.prefix(8))).font(.headline)
                                    Text(label(r,now:clock.date)).accessibilityIdentifier("coverage-state-"+r.id)
                                    Text("已记录至 "+Date(timeIntervalSince1970:r.recordedUntil/1000).formatted(date:.abbreviated,time:.standard)).font(.caption)
                                    if r.current(clock.date) || model.stopping.contains(r.id) {Button("停止此登记续报"){Task{await model.stop(r.id)}}.disabled(model.stopping.contains(r.id)).accessibilityIdentifier("coverage-stop-"+r.id)}
                                }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:10))
                            }
                        }
                    }
                    if model.records.isEmpty {Text("暂无可核验的登记记录。").foregroundStyle(.secondary)}
                }
            }
            Text("关闭此窗口不会停止采样。退出应用、暂停、冲突或出口改变会停止续报；恢复后需重新核验登记。退款申请可从“我的账号 → 订单与退款”提交。").font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(minWidth:730,minHeight:620).task{await model.refresh()}.onChange(of:model.policy?.id){_,_ in accepted=false}
    }
    private func label(_ r:ClaudeCoverageRecord,now:Date)->String {
        if model.stopping.contains(r.id){return "本机已停止续报，等待服务端确认"}
        if !r.current(now){return r.phase=="stopped" ? "已停止续报" : "记录已到期或需要重新核验"}
        if model.unconfirmed.contains(r.id){return "续报暂未确认，仅保留已记录窗口"}
        return model.tracking.contains(r.id) ? "本机正在采样，服务端已留存当前窗口" : "已有登记，本机未继续采样；可停止后重新登记"
    }
}
