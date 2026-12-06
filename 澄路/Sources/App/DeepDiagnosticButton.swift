import SwiftUI
struct DeepDiagnosticButton:View {
    @EnvironmentObject var model:AppModel
    @LocalState private var confirm=false
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Button(model.activeDiagnostic == .deep ? "深度检查中…" : model.guardStatus.phase=="protected" ? "开始 60 秒观察" : "启用防护并观察") {
                if model.guardStatus.phase=="protected" {Task{await model.deepSecurityCheck()}}else{confirm=true}
            }.buttonStyle(.borderedProminent)
                .disabled(model.diagnosticActionsDisabled)
            if model.activeDiagnostic == .deep {Text(model.deepCheckProgress).font(.caption)}
        }.confirmationDialog("启用完整防护并运行一分钟检查？",isPresented:$confirm,titleVisibility:.visible) {
            Button("启用防护并检查"){Task{await model.prepareAndRunDeepCheck()}}
        } message:{Text("必要时重连当前线路，网络会短暂中断；完成系统授权后自动检查。不会切换到其他线路。")}
    }
}
