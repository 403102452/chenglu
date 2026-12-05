import SwiftUI

struct ProcessSettings:View {
    @EnvironmentObject var model:AppModel
    @LocalState private var processes:[ManagedProcess]=[]
    @LocalState private var selection:Set<String>=[]
    @LocalState private var pending:[ManagedProcess]=[]
    @LocalState private var confirm=false
    @LocalState private var busy=false
    @LocalState private var detail="刷新后查看当前用户的 Claude / Claude Code 进程。"
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(detail).font(.system(size:12)).foregroundStyle(.secondary).textSelection(.enabled)
            ForEach(processes) {process in
                Toggle(isOn:Binding(get:{selection.contains(process.id)},set:{if $0{selection.insert(process.id)}else{selection.remove(process.id)}})) {
                    VStack(alignment:.leading,spacing:3) {
                        Text("\(process.kind) · PID \(process.pid)")
                        Text(process.executable).font(.system(size:10)).foregroundStyle(.secondary).textSelection(.enabled)
                        Text("启动于 \(process.startedAt.formatted())").font(.system(size:10)).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Button(busy ? "处理中…":"刷新进程"){refresh()}
                Button("请求退出所选进程",role:.destructive){pending=processes.filter{selection.contains($0.id)};confirm=true}.disabled(selection.isEmpty)
            }.disabled(busy)
            Text("仅对所选身份发送正常退出信号；不会强制杀死、关闭终端或批量结束其他 Node 进程。未保存的工作可能中断，请先保存。未识别的安装方式请在原应用中退出。").font(.system(size:11)).foregroundStyle(.secondary)
        }.disabled(busy)
        .confirmationDialog("退出所选的 \(pending.count) 个进程？",isPresented:$confirm,titleVisibility:.visible) {
            Button("请求退出",role:.destructive){closeSelected()}
            Button("取消",role:.cancel){pending=[]}
        } message:{Text("仅处理列表中已选择的进程，启动身份变化时跳过。请先保存正在进行的 Claude 会话或代码任务。")}
    }
    private func refresh() {
        busy=true
        Task {
            let result=await Task.detached{Result{try ManagedProcesses.list()}}.value
            switch result {
            case .success(let list):processes=list;selection.formIntersection(Set(list.map(\.id)));detail=list.isEmpty ? "未发现可识别的当前用户 Claude 进程。":"共 \(list.count) 个可识别进程，请按需选择。"
            case .failure(let error):processes=[];selection=[];detail=error.localizedDescription
            }
            busy=false
        }
    }
    private func closeSelected() {
        let targets=pending;pending=[];busy=true
        Task {
            let result=await Task.detached{()->(String,[ManagedProcess]?) in
                var messages:[String]=[]
                var sent:[ManagedProcess]=[]
                for target in targets {do{try ManagedProcesses.requestExit(target);sent.append(target)}catch{messages.append("PID \(target.pid)：\(error.localizedDescription)")}}
                let deadline=CaptivePolicy.continuousSeconds()+3
                while sent.contains(where:ManagedProcesses.isSameRunning) && CaptivePolicy.continuousSeconds()<deadline {try? await Task.sleep(nanoseconds:100_000_000)}
                for target in sent {
                    let state=ManagedProcesses.state(target)
                    messages.append("PID \(target.pid)："+(state == .running ? "已请求退出，仍在运行；可稍后刷新。":state == .ended ? "原进程已结束。":"已请求退出，但无法确认是否结束。"))
                }
                return (messages.joined(separator:"\n"),try? ManagedProcesses.list())
            }.value
            detail=result.0;processes=result.1 ?? [];selection=[];busy=false
            model.log("请求退出 Claude 进程",result.0)
        }
    }
}

struct NetworkRiskConfirmation:View {
    @EnvironmentObject var model:AppModel
    @Environment(\.dismiss) private var dismiss
    let action:NetworkRiskAction
    @StateObject private var confirmation=NetworkRiskConfirmationModel()
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            HStack(spacing:12){
                Image(systemName:"exclamationmark.shield.fill").font(.system(size:26)).foregroundStyle(Style.danger)
                VStack(alignment:.leading,spacing:4){
                    Text(action.title).font(.system(size:20,weight:.semibold))
                    Text("此操作将撤除或临时暂停全机防护，期间普通应用真实 IP 可能暴露。").font(.system(size:12.5)).foregroundStyle(Style.danger)
                }
            }
            Text("暂停或认证 Wi-Fi 期间仍保留已知 Claude 域名/网段受控与公网 IPv6 阻断；请先保存正在进行的工作。").font(.system(size:12.5)).foregroundStyle(.secondary)
            SurfaceCard(padding:14){
                VStack(alignment:.leading,spacing:10){
                    Text(confirmation.detail).font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment:.leading,spacing:8){
                            ForEach(["Claude 桌面端","Claude Cowork","Claude Code","Claude Code (Node)"],id:\.self){kind in
                                let group=confirmation.processes.filter{$0.kind==kind}
                                if !group.isEmpty {
                                    Toggle("先优雅关闭 \(kind)（\(group.count) 个）",isOn:Binding(get:{group.allSatisfy{confirmation.selected.contains($0.id)}},set:{value in for p in group{if value{confirmation.selected.insert(p.id)}else{confirmation.selected.remove(p.id)}}}))
                                        .font(.system(size:13,weight:.medium))
                                    ForEach(group){p in Text("PID \(p.pid) · \(p.executable)").font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary).textSelection(.enabled).padding(.leading,20)}
                                }
                            }
                        }
                    }.frame(maxHeight:160).disabled(confirmation.busy)
                    Text("Claude Code 默认不勾选关闭；绝不强杀终端或其他 Node 进程。所选进程确认退出后才会继续执行防护切换。").font(.system(size:11)).foregroundStyle(.secondary)
                }
            }
            HStack{Button("刷新进程"){Task{await confirmation.refresh()}}.disabled(confirmation.busy);Spacer();Button("取消"){model.requestedPauseMinutes=nil;dismiss()}.disabled(confirmation.busy);Button(confirmation.busy ? "处理中…":"确认"+action.title,role:.destructive){perform()}.buttonStyle(.borderedProminent).tint(Style.danger).disabled(confirmation.busy || !confirmation.ready)}
        }.padding(26).frame(width:620).background(Style.background)
        .interactiveDismissDisabled(confirmation.busy)
        .task{await confirmation.refresh()}
    }
    private func perform(){
        Task {
            guard await confirmation.confirm() else{return}
            model.requestedPauseMinutes=nil;dismiss()
            switch action{case .pause(let minutes):await model.pause(minutes:minutes);case .wifiLogin:await model.guardAction("wifi-login");case .disconnect:_ = await model.disconnect();case .quit:await model.stopAndQuit();case .recover:await model.recover()}
        }
    }
}
