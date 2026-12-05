import SwiftUI

struct ClockSettings:View {
    @EnvironmentObject var model:AppModel
    @LocalState private var confirm=false
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(model.timeCheckDetail).font(.system(size:13)).foregroundStyle(.secondary)
            if let reference=model.timeReference {Text("上次检查：\(reference.measuredAt.formatted()) · Cloudflare / Google").font(.system(size:11)).foregroundStyle(.secondary)}
            if let result=model.guardStatus.clockCalibration {Text("最近校准并读回：\(result.correctedAt.formatted())").font(.system(size:11)).foregroundStyle(.secondary)}
            HStack {
                Button(model.timeCheckBusy ? "检查中…" : "检查参考时间"){Task{await model.checkSystemTime()}}.disabled(model.guardStatus.phase != "protected")
                Button("校准电脑时间"){confirm=true}.disabled(model.guardStatus.phase != "protected")
                Button("打开系统日期与时间"){NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.Date-Time-Settings.extension")!)}
            }.disabled(model.timeCheckBusy || model.guardBusy || model.working)
            Text("校准需完整防护连接和管理员授权。通过代理校验两个HTTPS来源；来源不一致、证书失败或偏差超过24小时均不改时钟。校准影响所有应用，保留时区及系统自动时间设置。").font(.system(size:12)).foregroundStyle(.secondary)
        }
        .confirmationDialog("校准这台 Mac 的系统时间？",isPresented:$confirm,titleVisibility:.visible) {
            Button("重新测量并校准"){Task{await model.calibrateSystemTime()}}
        } message:{Text("后台会重新核对两个HTTPS来源，通过后调整整个系统时钟并读回。此操作会影响应用计时和日志时间；macOS 将要求管理员授权。")}
    }
}
