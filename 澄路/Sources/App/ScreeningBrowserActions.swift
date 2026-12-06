import SwiftUI

struct ScreeningBrowserActions:View {
    @EnvironmentObject var model:AppModel
    let row:NodeScreeningResult
    let report:NodeScreeningReport
    @LocalState private var confirmConnection=false
    private var current:Bool {guard model.screeningReport?.id==report.id else{return false};return model.profiles.first(where:{$0.id==report.profileID}).map{model.screeningReportCurrent($0)} ?? false}
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Text("验证方法：使用此线路打开 \(report.target.title) 官网，按页面提示完成验证或登录，确认能正常进入后返回这里。403 也可能是访问被拒绝，浏览器页面会提供更具体的原因。")
                .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if let check=model.browserCheck(row,report:report) {
                Text(check.accessible ? "浏览器正常访问 · 用户确认 · \(check.confirmedAt.formatted(date:.omitted,time:.shortened))" : "用户反馈仍无法访问：请按官网提示处理；持续失败可联系站点支持或稍后重试。")
                    .font(.system(size:12)).foregroundStyle(check.accessible ? Style.accent : Style.caution).fixedSize(horizontal:false,vertical:true)
            }
            HStack {
                Button(model.browserReady(row,report:report) ? "打开浏览器验证" : "连接此线路并验证") {
                    if model.browserReady(row,report:report){Task{await model.openScreeningBrowser(row,report:report)}}
                    else{confirmConnection=true}
                }
                .accessibilityIdentifier("screening-browser-open")
                .disabled(!current || model.screeningActionsBusy)
                if let visit=model.screeningBrowserVisit,visit.reportID==report.id,visit.rowID==row.id {
                    Button("已能正常访问"){Task{await model.confirmScreeningBrowser(row,report:report,accessible:true)}}
                        .disabled(model.screeningActionsBusy)
                    Button("仍无法访问"){Task{await model.confirmScreeningBrowser(row,report:report,accessible:false)}}
                        .disabled(model.screeningActionsBusy)
                }
            }
            Text("浏览器结果由你确认并单独记录；不改写自动请求、IP 信誉或账号安全结论。请勿同时使用浏览器的独立 VPN / 代理扩展。")
                .font(.system(size:11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        .padding(.top,6)
        .alert("连接此线路并打开官网？",isPresented:$confirmConnection) {
            Button("取消",role:.cancel){}
            Button("连接并打开"){Task{await model.openScreeningBrowser(row,report:report,connectIfNeeded:true)}}
        }message:{Text("将固定连接“\(row.name)”，核对出口与报告一致后打开 \(report.target.title)。切换期间会暂时断网，全机防护保持阻断；验证后保留此线路。")}
    }
}
