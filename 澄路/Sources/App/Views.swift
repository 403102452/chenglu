import SwiftUI
import Charts
import UniformTypeIdentifiers

// 显式使用稳定的 State 属性包装器，兼容仅安装 Command Line Tools 的构建环境。
typealias LocalState<Value> = SwiftUI.State<Value>

enum Page: String, CaseIterable, Identifiable {
    case overview = "概览", nodes = "线路", profiles = "配置", diagnostics = "安全检查", activity = "活动记录", business = "业务中心", help = "帮助", settings = "设置"
    var id: String { rawValue }
    var symbol: String {
        switch self { case .overview: return "point.3.connected.trianglepath.dotted"; case .nodes: return "arrow.triangle.branch"; case .profiles: return "square.stack.3d.up"; case .diagnostics: return "stethoscope"; case .activity: return "clock.arrow.circlepath"; case .business:return "person.crop.rectangle"; case .help:return "questionmark.circle"; case .settings: return "slider.horizontal.3" }
    }
}

enum Style {
    static let accent = Color(nsColor: NSColor(name:NSColor.Name("ChengluAccent")) { appearance in
        appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            ? NSColor(red:0.48,green:0.80,blue:0.73,alpha:1)
            : NSColor(red:0.12,green:0.40,blue:0.39,alpha:1)
    })
    static let background = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let separator = Color.primary.opacity(0.10)
}

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var page: Page = .overview
    @LocalState private var showImport = false
    @LocalState private var showOnboarding = false
    @LocalState private var timezone=TimeZone.current.identifier

    var body: some View {
        HStack(spacing:0) {
            sidebar
            Divider()
            VStack(spacing:0) {
                header
                Divider().opacity(0.5)
                ScrollView {
                    VStack(alignment:.leading, spacing:24) {
                        if model.needsRecovery && !model.phase.isConnected { recoveryBanner }
                        if !model.localStorageNotice.isEmpty {
                            VStack(alignment:.leading,spacing:8) {
                                Label("本地数据需要留意",systemImage:"externaldrive.badge.exclamationmark").font(.headline)
                                Text(model.localStorageNotice).font(.callout).textSelection(.enabled)
                                Button("打开数据文件夹") { NSWorkspace.shared.open(Paths.root) }
                            }.padding().frame(maxWidth:.infinity,alignment:.leading).background(Color.orange.opacity(0.1),in:RoundedRectangle(cornerRadius:8))
                        }
                        switch page {
                        case .overview: overview
                        case .nodes: nodes
                        case .profiles: profiles
                        case .diagnostics: diagnostics
                        case .activity: activity
                        case .business: BusinessCenterView(section:model.businessSection).environmentObject(model)
                        case .help: HelpView()
                        case .settings: settings
                        }
                    }.padding(32).frame(maxWidth:1100,alignment:.leading).frame(maxWidth:.infinity)
                }
            }.background(Style.background)
        }
        .onChange(of:model.businessNavigationID){_,_ in page = .business}
        .frame(minWidth:960,minHeight:660)
        .tint(Style.accent)
        .sheet(isPresented:$showImport) { ImportView().environmentObject(model) }
        .sheet(isPresented:$showOnboarding) {
            FirstUseView { destination in
                model.preferences.onboardingDismissed=true;model.save();showOnboarding=false
                if let destination {page=destination}
            }.environmentObject(model)
        }
        .task {if model.businessSection != "account"{page = .business};if (model.preferences.onboardingDismissed ?? model.preferences.onboardingComplete) != true && model.profiles.isEmpty && !model.hasActiveSession {showOnboarding=true}}

        .alert("操作未完成",isPresented:Binding(get:{model.errorMessage != nil},set:{if !$0 {model.errorMessage=nil}})) {
            Button("知道了",role:.cancel) { model.errorMessage=nil }
        } message: { Text(model.errorMessage ?? "") }
        .sheet(item:$model.networkRiskAction){action in NetworkRiskConfirmation(action:action).environmentObject(model)}

    }

    private var sidebar: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                Image(systemName:"point.3.connected.trianglepath.dotted").font(.system(size:28,weight:.medium)).foregroundStyle(Style.accent)
                VStack(alignment:.leading,spacing:2) { Text("澄路").font(.system(size:23,weight:.semibold));Text("自己的线路，清楚的连接").font(.system(size:10)).foregroundStyle(.secondary) }
            }.padding(.top,24).padding(.bottom,32).padding(.horizontal,20)
            ForEach(Page.allCases) { item in
                Button { page=item } label: {
                    HStack(spacing:12) { Image(systemName:item.symbol).font(.system(size:16)).frame(width:22);Text(item.rawValue).font(.system(size:14,weight:page == item ? .semibold : .regular));Spacer() }
                        .padding(.horizontal,14).padding(.vertical,12).contentShape(Rectangle())
                        .background(page == item ? Style.accent.opacity(0.12) : Color.clear,in:RoundedRectangle(cornerRadius:8))
                        .foregroundStyle(page == item ? Style.accent : Color.primary)
                }.buttonStyle(.plain).padding(.horizontal,12).padding(.bottom,3).accessibilityAddTraits(page == item ? .isSelected : [])
            }
            Spacer()
            VStack(alignment:.leading,spacing:10) {
                HStack(spacing:7) { Circle().fill(model.phase.isConnected ? Style.accent : Color.secondary).frame(width:6,height:6);Text(model.preactivationActive ? "开通前阻断" : model.phase.isConnected ? "连接运行中" : "尚未连接").font(.system(size:12,weight:.medium)) }
                Text("开发验证版 0.2.0\n数据保存在这台 Mac 上").font(.system(size:11)).foregroundStyle(.secondary).lineSpacing(4)
                Button("恢复网络") { model.networkRiskAction = .recover }.font(.system(size:12)).buttonStyle(.link).disabled(model.phase.isBusy || model.working)
            }.padding(22)
        }.frame(width:216).background(.regularMaterial)
    }

    private var header: some View {
        HStack {
            Text(page.rawValue).font(.system(size:16,weight:.semibold))
            Button("准备清单"){showOnboarding=true}.font(.system(size:12)).buttonStyle(.link)
            Spacer()
            if model.importBusy || model.working || model.phase.isBusy { ProgressView().controlSize(.small) }
            Label(model.fullProtection ? "系统防护" : model.systemApplied ? "系统代理" : "本地连接",systemImage:model.fullProtection ? "shield" : "link").font(.system(size:11)).foregroundStyle(.secondary)
            if model.phase.isConnected { Label("运行中",systemImage:"checkmark.circle.fill").font(.system(size:11,weight:.medium)).foregroundStyle(Style.accent).padding(.horizontal,10).padding(.vertical,5).background(Style.accent.opacity(0.08),in:Capsule()) }
        }.padding(.horizontal,32).frame(height:64)
    }

    private var recoveryBanner: some View {
        HStack(alignment:.top,spacing:12) {
            Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange)
            VStack(alignment:.leading,spacing:5) { Text("还有一份系统代理备份").fontWeight(.semibold);Text("先恢复上次的网络设置，再开始新的连接。").font(.system(size:12)).foregroundStyle(.secondary) }
            Spacer();Button("恢复网络") { model.networkRiskAction = .recover }.disabled(model.phase.isBusy || model.working)
        }.padding(16).background(Color.orange.opacity(0.08),in:RoundedRectangle(cornerRadius:10))
    }

    private var overview: some View {
        VStack(alignment:.leading,spacing:30) {
            HStack(alignment:.top,spacing:24) {
                VStack(alignment:.leading,spacing:10) {
                    Text(model.connectionTitle).font(.system(size:30,weight:.semibold))
                    Text(model.statusDetail).font(.system(size:13)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).frame(maxWidth:470,alignment:.leading)
                    if model.guardStatus.mode=="wifi-login",model.guardStatus.phase=="paused",let until=model.guardStatus.pauseUntil {
                        Text("最迟于 \(until.formatted(date:.omitted,time:.shortened)) 结束暂停").font(.system(size:12,weight:.medium)).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength:0)
                VStack(alignment:.trailing,spacing:10) {
                    mainButton
                    if model.phase.isConnected {
                        Menu("暂停连接") { ForEach([10,30,60],id:\.self) { n in Button("\(n) 分钟") { model.requestedPauseMinutes=n } } }.menuStyle(.borderlessButton).fixedSize().font(.system(size:12))
                    }
                    if model.systemProtectionActive && !model.preactivationActive && model.guardStatus.phase != "paused" {
                        Button("认证 Wi-Fi"){model.networkRiskAction = .wifiLogin}.disabled(model.guardBusy || model.phase.isBusy).font(.system(size:12))
                    }
                }
            }
            routeMap
            if let usage=model.guardStatus.usage {
                VStack(alignment:.leading,spacing:4) {
                    Text("本机本月采样用量 · "+usage.period+" UTC").font(.system(size:12)).foregroundStyle(.secondary)
                    Text(Formatters.bytes(usage.upload+usage.download)+" · 待同步 \(usage.pending) 条").font(.system(size:14,weight:.medium))
                    if model.guardStatus.usageSyncFailed==true {Text("最近补报未完成，记录保留并自动重试。").foregroundStyle(.orange).font(.system(size:12))}
                    if usage.undated>0 {Text("旧版 \(usage.undated) 条记录缺少采样日期，未并入本月采样值。").foregroundStyle(.secondary).font(.system(size:12))}
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            HStack(alignment:.top,spacing:0) {
                metric("下载速度",value:Formatters.rate(model.downloadRate),icon:"arrow.down",footer:"本次下载 " + Formatters.bytes(model.downloadTotal))
                Divider().frame(height:76).padding(.horizontal,28)
                metric("上传速度",value:Formatters.rate(model.uploadRate),icon:"arrow.up",footer:"本次上传 " + Formatters.bytes(model.uploadTotal))
                Spacer()
                VStack(alignment:.trailing,spacing:9) {
                    Text("当前出口").font(.system(size:12)).foregroundStyle(.secondary)
                    Text(model.exitIP).font(.system(size:18,weight:.medium,design:.monospaced)).textSelection(.enabled)
                    Button("检测出口") { page = .diagnostics;Task { await model.diagnose() } }.buttonStyle(.link).font(.system(size:12)).disabled(!model.phase.isConnected || model.working)
                }
            }
            VStack(alignment:.leading,spacing:14) {
                HStack { Text("最近 1 分钟").font(.system(size:13,weight:.semibold));Spacer();Text("下载速率").font(.system(size:11)).foregroundStyle(.secondary) }
                if model.history.isEmpty {
                    ZStack { Path { p in p.move(to:CGPoint(x:0,y:74));p.addLine(to:CGPoint(x:800,y:74)) }.stroke(Style.separator,style:StrokeStyle(lineWidth:1,dash:[4,4]));Text("连接后显示真实流量").font(.system(size:12)).foregroundStyle(.secondary) }.frame(height:110).clipped()
                } else {
                    Chart(Array(model.history.enumerated()),id:\.offset) { item in
                        AreaMark(x:.value("采样",item.offset),y:.value("下载速率",item.element)).foregroundStyle(Style.accent.opacity(0.12))
                        LineMark(x:.value("采样",item.offset),y:.value("下载速率",item.element)).foregroundStyle(Style.accent).lineStyle(StrokeStyle(lineWidth:1.8))
                    }.chartXAxis(.hidden).chartYAxis(.hidden).chartYScale(domain:0...max(1024,(model.history.max() ?? 0)*1.1)).frame(height:110).accessibilityLabel("最近一分钟下载速率")
                }
            }.padding(20).background(Style.surface,in:RoundedRectangle(cornerRadius:12))
            HStack(alignment:.top,spacing:28) {
                VStack(alignment:.leading,spacing:10) {
                    Text("正在使用").font(.system(size:13,weight:.semibold))
                    if let profile = model.selectedProfile {
                        Text(profile.name).font(.system(size:15,weight:.medium));Text(profile.source).font(.system(size:12)).foregroundStyle(.secondary)
                        Button("管理配置") { page = .profiles }.buttonStyle(.link).font(.system(size:12))
                    } else { Text("还没有配置").foregroundStyle(.secondary);Button("添加订阅或节点") {showImport=true}.buttonStyle(.link) }
                }.frame(maxWidth:.infinity,alignment:.leading)
                VStack(alignment:.leading,spacing:10) {
                    Text("连接范围").font(.system(size:13,weight:.semibold))
                    Text(model.fullProtection ? "全机 TUN + 系统 IPv6 阻断" : model.preferences.systemProxy ? "支持系统代理的应用" : "手动配置代理的应用").font(.system(size:15,weight:.medium))
                    Text(model.fullProtection ? "防护由后台服务维持。当前出口不可用时保持阻断；泄漏实测结果在安全检查中单独展示。" : "本地代理模式不提供系统级阻断，忽略代理的应用可能直接联网。").font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }
    }

    @ViewBuilder private var mainButton: some View {
        if model.preactivationActive {
            if model.selectedProfile != nil {Button("连接已选出口"){Task{await model.connect()}}.buttonStyle(.borderedProminent).disabled(!model.canConnect)}
            else {Button("添加出口"){showImport=true}.buttonStyle(.borderedProminent)}
        } else if model.systemProtectionActive && !model.systemProtectionConnected {
            Button("重试当前出口"){Task{await model.guardAction("resume")}}.buttonStyle(.borderedProminent).disabled(model.guardBusy || model.phase.isBusy)
        } else if model.guardStatus.phase == "paused" {
            Button("恢复完整防护"){Task{await model.guardAction("resume")}}.buttonStyle(.borderedProminent).disabled(model.guardBusy)
        } else if model.phase.isConnected {
            Button { model.networkRiskAction = .disconnect } label: { Label("断开连接",systemImage:"power").frame(width:116,height:28) }.buttonStyle(.bordered)
        } else if model.needsRecovery || model.hasActiveSession {
            Button { model.networkRiskAction = .recover } label: { Label("恢复网络",systemImage:"arrow.counterclockwise").frame(width:116,height:28) }.buttonStyle(.borderedProminent).disabled(model.phase.isBusy || model.working)
        } else if model.profiles.isEmpty {
            Button { showImport=true } label: { Label("添加配置",systemImage:"plus").frame(width:116,height:28) }.buttonStyle(.borderedProminent)
        } else {
            Button { Task { await model.connect() } } label: { Label(model.phase.isBusy ? "请稍候" : "开始连接",systemImage:"power").frame(width:116,height:28) }.buttonStyle(.borderedProminent).disabled(!model.canConnect)
        }
    }
    private var routeMap: some View {
        HStack(spacing:0) {
            routePoint(symbol:"laptopcomputer",title:"这台 Mac",detail:"\(Host.current().localizedName ?? "我的电脑")",active:true)
            routeLine
            routePoint(symbol:"arrow.triangle.branch",title:model.phase.isConnected ? "线路已接入" : "等待连接",detail:model.actualNode.isEmpty ? "选择你的出口" : model.actualNode.replacingOccurrences(of:"节点 / ",with:""),active:model.phase.isConnected)
            routeLine
            routePoint(symbol:"globe.asia.australia",title:"互联网",detail:model.phase.isConnected ? "通过所选线路访问" : "尚未建立代理",active:model.phase.isConnected)
        }.padding(.vertical,26).padding(.horizontal,12).background(Style.accent.opacity(0.045),in:RoundedRectangle(cornerRadius:14))
    }
    private func routePoint(symbol:String,title:String,detail:String,active:Bool)->some View {
        VStack(spacing:10) {
            Image(systemName:symbol).font(.system(size:26,weight:.light)).frame(width:58,height:58).background(Style.surface,in:Circle()).overlay(Circle().stroke(active ? Style.accent.opacity(0.3) : Style.separator,lineWidth:1)).foregroundStyle(active ? Style.accent : Color.secondary)
            Text(title).font(.system(size:13,weight:.semibold));Text(detail).font(.system(size:11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }.frame(width:160)
    }
    private var routeLine: some View {
        Rectangle().fill(model.phase.isConnected ? Style.accent.opacity(0.4) : Style.separator).frame(height:1).overlay(Image(systemName:"chevron.right").font(.system(size:9)).foregroundStyle(.secondary).padding(4).background(Style.background)).offset(y:-21).frame(maxWidth:.infinity)
    }
    private func metric(_ title:String,value:String,icon:String,footer:String)->some View {
        VStack(alignment:.leading,spacing:8) { Label(title,systemImage:icon).font(.system(size:12)).foregroundStyle(.secondary);Text(value).font(.system(size:26,weight:.medium,design:.rounded)).monospacedDigit();Text(footer).font(.system(size:11)).foregroundStyle(.secondary) }
    }

    private var nodes: some View {
        VStack(alignment:.leading,spacing:20) {
            sectionHeading("选择你的线路",subtitle:"自动优选按延迟选择节点，也可以固定使用某一条。") {
                Button {Task{await model.testNodes()}} label:{Label(model.testingNodes ? "正在测试…" : "测试延迟",systemImage:"waveform.path.ecg")}.disabled(!model.phase.isConnected || model.testingNodes)
            }
            HStack {
                Button(model.speedBusy ? "正在测速…" : "下载测速（5 MB）"){model.startSpeedMeasurement()}.disabled(model.speedContext==nil || model.speedBusy)
                if model.speedBusy{Button("取消测速"){model.cancelSpeedMeasurement()}}
                Button(model.feedbackBusy ? "正在处理反馈…" : "这条线路不好用"){Task{await model.reportPoorLine()}}.disabled(!model.phase.isConnected || model.testingNodes || model.feedbackBusy)
                Button("重试同步反馈"){Task{await model.retryLineFeedback()}}.disabled(model.feedbackBusy)
            }
            Text(model.speedDetail).font(.system(size:12)).foregroundStyle(.secondary)
            if let sample=model.speedMeasurement{Text(String(format:"上次成功：%.1f Mbps · ",sample.megabitsPerSecond)+sample.node+" · "+sample.measuredAt.formatted(date:.abbreviated,time:.shortened)).font(.system(size:12)).foregroundStyle(.secondary)}
            Text("下载测速经当前代理访问Cloudflare，最多下载5 MB，最长20秒。反馈保存在本机；已绑定的设备会在本机业务中心创建工单，不含节点地址或凭据。").font(.system(size:11)).foregroundStyle(.secondary)
            if !model.phase.isConnected { emptyState("连接后查看线路",detail:"节点由连接内核读取。请先在概览中连接，配置中的节点会显示在这里。",symbol:"arrow.triangle.branch") { Button("回到概览") {page = .overview} } }
            else {
                Button {Task{await model.selectNode(ConfigFactory.automatic)}} label:{
                    HStack(spacing:14){Image(systemName:"sparkle").foregroundStyle(Style.accent);VStack(alignment:.leading,spacing:4){Text("自动优选").fontWeight(.semibold);Text("当前：" + model.actualNode.replacingOccurrences(of:"节点 / ",with:"")).font(.system(size:12)).foregroundStyle(.secondary)};Spacer();if model.selectedNode == ConfigFactory.automatic {Image(systemName:"checkmark.circle.fill").foregroundStyle(Style.accent)}}.padding(18).contentShape(Rectangle())
                }.buttonStyle(.plain).background(Style.accent.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
                LazyVStack(spacing:0) {
                    ForEach(model.nodes) { node in
                        Button {Task{await model.selectNode(node.name)}} label:{
                            HStack(spacing:14){Image(systemName:"network").foregroundStyle(.secondary);VStack(alignment:.leading,spacing:5){Text(node.name.replacingOccurrences(of:"节点 / ",with:"")).font(.system(size:14,weight:.medium));Text(node.type).font(.system(size:11)).foregroundStyle(.secondary)};Spacer();Text(node.delay.map{"\($0) ms"} ?? (node.alive ? "未测速" : "暂不可达")).font(.system(size:12,design:.monospaced)).foregroundStyle(node.alive ? Color.secondary : Color.orange);Image(systemName:model.selectedNode == node.name ? "checkmark.circle.fill" : "circle").foregroundStyle(model.selectedNode == node.name ? Style.accent : Color.secondary.opacity(0.4))}.padding(.vertical,16).padding(.horizontal,12).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
        }
    }

    private var profiles: some View {
        VStack(alignment:.leading,spacing:22) {
            sectionHeading("你的配置",subtitle:"订阅地址保存在钥匙串，节点配置只保存在这台 Mac。") {Button{showImport=true}label:{Label("添加配置",systemImage:"plus")}.buttonStyle(.borderedProminent).disabled(model.phase.isConnected || model.phase.isBusy || model.importBusy)}
            if model.profiles.isEmpty { emptyState("从一条线路开始",detail:"支持 HTTPS 订阅、Clash/Mihomo 配置和常用节点分享链接。",symbol:"square.stack.3d.up") {Button("添加第一份配置"){showImport=true}.buttonStyle(.borderedProminent)} }
            ForEach(model.profiles) { profile in
                ProfileRow(profile:profile).environmentObject(model)
            }
            if model.phase.isConnected { Text("断开连接后，可以切换、更新或删除配置。").font(.system(size:12)).foregroundStyle(.secondary) }
        }
    }

    private var diagnostics: some View {
        VStack(alignment:.leading,spacing:22) {
            sectionHeading("让连接问题更清楚",subtitle:"检查真实状态。出口检测会经本地代理访问 Cloudflare。") {Button {Task{await model.diagnose()}} label:{Label(model.working ? "正在检查…" : "开始诊断",systemImage:"stethoscope")}.buttonStyle(.borderedProminent).disabled(model.working || model.phase.isBusy)}
            DisclosureGroup("怎样理解检测结果") {VStack(alignment:.leading,spacing:8){ForEach(DiagnosticEvidencePolicy.scopeNotes,id:\.self){Text($0).font(.callout).foregroundStyle(.secondary)}}.padding(.top,8)}
            Button("一分钟深度检查"){Task{await model.deepSecurityCheck()}}.disabled(model.working || model.guardStatus.phase != "protected")
            if !model.deepCheckProgress.isEmpty{Text(model.deepCheckProgress).font(.system(size:12)).foregroundStyle(.secondary)}
            Button("独立浏览器实测"){Task{await model.browserSecurityCheck()}}.disabled(model.working || model.phase.isBusy)
            Menu("选择浏览器实测") {
                ForEach(BrowserProtection.browsers,id:\.bundleID){browser in
                    if NSWorkspace.shared.urlForApplication(withBundleIdentifier:browser.bundleID) != nil{Button(browser.name){Task{await model.browserSecurityCheck(bundleID:browser.bundleID)}}}
                }
                if NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.Safari") != nil{Button("Safari"){Task{await model.browserSecurityCheck(bundleID:"com.apple.Safari")}}}
            }.disabled(model.working || model.phase.isBusy)
            Text("浏览器检测会打开默认浏览器，先由你点击开始；需要业务中心已绑定本机测试设备。").font(.system(size:11)).foregroundStyle(.secondary)
            if !model.doctorReports.isEmpty {
                Menu("检查历史（\(model.doctorReports.count)）") {ForEach(model.doctorReports){report in Button("\(report.startedAt.formatted(date:.abbreviated,time:.shortened)) · \(report.kind) · \(report.passed)项通过"){model.showDoctorReport(report.id)}}}
                if let id=model.currentReportID {Text(id).font(.system(size:11)).foregroundStyle(.secondary).textSelection(.enabled)}
            }
            if model.diagnostics.isEmpty {emptyState("还没有检查记录",detail:"先连接，再检查内核、代理设置、出口连通性和其他代理。无法验证的项目会标为“未检测”。",symbol:"checkmark.shield") {Button("开始诊断"){Task{await model.diagnose()}}.disabled(model.working)}}
            else {
                VStack(spacing:0) {
                    ForEach(model.diagnostics) { item in
                        HStack(alignment:.top,spacing:14) {
                            Image(systemName:verdictSymbol(item.verdict)).foregroundStyle(verdictColor(item.verdict)).frame(width:20).padding(.top,2)
                            VStack(alignment:.leading,spacing:6){Text(item.id+" · "+item.title).font(.system(size:14,weight:.semibold));Text(item.detail).font(.system(size:12)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)}
                            Spacer(minLength:12);Text(item.verdict.rawValue).font(.system(size:11,weight:.medium)).foregroundStyle(verdictColor(item.verdict))
                        }.padding(.vertical,18);Divider()
                    }
                }
                Button("导出脱敏诊断") {exportReport()}.buttonStyle(.bordered)
            }
        }
    }
    private func verdictSymbol(_ value:Diagnostic.Verdict)->String { switch value {case .pass:return "checkmark.circle.fill";case .warning:return "exclamationmark.circle";case .unknown:return "minus.circle";case .fail:return "xmark.circle.fill";case .info:return "info.circle"} }
    private func verdictColor(_ value:Diagnostic.Verdict)->Color { switch value {case .pass:return Style.accent;case .warning:return .orange;case .unknown,.info:return .secondary;case .fail:return .red} }
    private func exportReport(){let panel=NSSavePanel();panel.nameFieldStringValue="澄路-连接诊断.txt";panel.allowedContentTypes=[.plainText];if panel.runModal() == .OK,let url=panel.url{do{try model.exportDiagnostics().write(to:url,atomically:true,encoding:.utf8)}catch{model.errorMessage="导出失败，请选择可写入的位置。"}}}

    private var activity: some View {
        VStack(alignment:.leading,spacing:22) {
            sectionHeading("最近发生的事",subtitle:"只保留本机最近 100 条连接和操作记录，不记录浏览内容。") {Button("清空记录"){model.clearHistory()}.disabled(model.events.isEmpty)}
            if model.events.isEmpty {emptyState("这里会留下连接的足迹",detail:"配置导入、连接变化和诊断操作将在这里显示。",symbol:"clock.arrow.circlepath"){EmptyView()}}
            ForEach(model.events) { event in
                HStack(alignment:.top,spacing:20) {
                    Text(event.date.formatted(date:.abbreviated,time:.shortened)).font(.system(size:11)).foregroundStyle(.secondary).frame(width:120,alignment:.leading)
                    VStack(alignment:.leading,spacing:5) {Text(event.title).font(.system(size:14,weight:.medium));if !event.detail.isEmpty {Text(event.detail).font(.system(size:12)).foregroundStyle(.secondary)}}
                    Spacer()
                }.padding(.vertical,8);Divider()
            }
        }
    }

    private var settings: some View {
        VStack(alignment:.leading,spacing:22) {
            Text("按你的习惯连接").font(.system(size:25,weight:.semibold))
            Form {
                Section("开通前先断网") {
                    Toggle("只允许局域网，等待出口开通",isOn:Binding(get:{model.preactivationActive},set:{enabled in Task{await model.setPreactivation(enabled)}}))
                        .disabled(model.guardBusy || model.working || model.phase.isBusy || (model.hasActiveSession && !model.preactivationActive))
                    Text("开启和关闭都需要管理员授权；关闭窗口仍保持阻断。没有出口时不启动代理内核。可使用本机业务中心或导入本地配置；公网订阅需提前下载。开始连接时后台会通过固定加密解析器解析节点，普通应用仍被阻断。").font(.system(size:12)).foregroundStyle(.secondary)
                }
                Section("连接") {
                    Label("全局公网出口 · IPv4 + 系统阻止 IPv6 绕行",systemImage:"shield.fill")
                    Text("需要管理员授权安装后台服务；关闭界面后继续防护。首次接管前会检查其他网络软件冲突。").font(.system(size:12)).foregroundStyle(.secondary)
                    Text("所有公网应用使用同一固定出口，不按网站、地区或应用分流；保留明确的暂停状态。").font(.system(size:12)).foregroundStyle(.secondary)
                    Toggle("允许局域网直接访问",isOn:$model.preferences.allowLAN)
                    Text("打印机、路由器和 NAS 等私有地址走直连。").font(.system(size:12)).foregroundStyle(.secondary)
                    TextField("预期出口IPv4（可选）",text:Binding(get:{model.guardOptions.expectedExitIPv4 ?? ""},set:{model.guardOptions.expectedExitIPv4=$0.isEmpty ? nil : $0}))
                    TextField("局域网直连CIDR（逗号分隔）",text:Binding(get:{model.guardOptions.exceptions.joined(separator:",")},set:{model.guardOptions.exceptions=$0.split(separator:",").map{$0.trimmingCharacters(in:.whitespaces)}}))
                    Text("首次连通后会锁定会话IPv4；同一出口内自动切线须核对IP一致。不同IP的节点请分成不同出口。不允许公网直连例外，IPv6始终阻断。").font(.system(size:12)).foregroundStyle(.secondary)
                    TextField("HTTP / SOCKS 端口",value:$model.preferences.mixedPort,format:.number.grouping(.never))
                    TextField("本机控制端口",value:$model.preferences.controllerPort,format:.number.grouping(.never))
                }.disabled(model.hasActiveSession || model.phase.isBusy)
                Section("通用") {
                    Button("连接准备清单"){showOnboarding=true}
                    Toggle("状态、工单与到期通知",isOn:Binding(get:{model.preferences.notifications},set:{enabled in Task{await model.setNotifications(enabled)}}))
                    BusinessNotificationSettings()
                    Text("关闭窗口或隐藏界面仍可提醒；退出客户端后不发送系统通知。工单和授权结果保留在业务中心。").font(.system(size:12)).foregroundStyle(.secondary)
                    Toggle("登录后打开澄路",isOn:Binding(get:{model.loginLaunchEnabled},set:{model.setLoginLaunch($0)}))
                    Text(model.timezoneDetail).font(.system(size:12)).foregroundStyle(.secondary)
                    if let zone=model.currentExitTimezone {Button("将系统时区设为出口时区："+zone){timezone=zone;Task{await model.guardAction("timezone",extra:["zone":zone])}}.disabled(model.guardBusy)}
                    TextField("系统时区标识",text:$timezone)
                    HStack{Button("应用时区"){Task{await model.guardAction("timezone",extra:["zone":timezone])}};Button("恢复之前的时区"){Task{await model.guardAction("timezone-restore")}}}.disabled(model.guardBusy)
                    Text("时区差异仅作信息提示，不要求与出口一致。请保留符合你实际使用习惯的时区与语言；如主动更改，需要管理员授权，原值保留用于恢复。").font(.system(size:12)).foregroundStyle(.secondary)
                }
                Section("系统时间") {ClockSettings().environmentObject(model)}
                Section("残留系统代理") {
                    Text("仅在没有活动 VPN/隧道/冲突进程，且本机代理端口明确拒绝连接时可清理。PAC、外部代理或检测不明的配置保留。").font(.caption)
                    HStack{Button("一键关闭残留系统代理"){Task{await model.cleanStaleProxy(undo:false)}};Button("撤销清理（2 分钟内）"){Task{await model.cleanStaleProxy(undo:true)}}}.disabled(model.working || model.guardBusy || model.phase.isConnected)
                }
                Section("Claude 后台进程") {ProcessSettings().environmentObject(model)}
                Section("客户端更新") {UpdateSettings().environmentObject(model)}
                Section("后台服务") {
                    BusinessServiceSettings().environmentObject(model)
                    Button("卸载网络防护后台"){Task{await model.uninstallGuard()}}.disabled(model.hasActiveSession || model.guardBusy || model.working)
                    Text("卸载网络后台需管理员授权；本机配置与账户数据库保留。业务后台停止或移除前，请先断开当前防护连接。").font(.system(size:12)).foregroundStyle(.secondary)
                }
                Section("浏览器保护") {
                    Button("设置 Chrome / Edge / Brave / Firefox 防护"){model.configureBrowser("all")}
                    Text("打开描述文件后，在系统设置中审阅安装，再重启浏览器。此设置限制 WebRTC 非代理 UDP，可能影响音视频通话；不会安装证书或远程管理。").font(.system(size:12)).foregroundStyle(.secondary)
                    Button("打开系统设置，查看或移除浏览器策略"){model.openBrowserPolicySettings()}
                }
                Section("外观") {
                    Picker("颜色模式",selection:$model.preferences.appearance){Text("跟随系统").tag("system");Text("浅色").tag("light");Text("深色").tag("dark")}
                    Toggle("菜单栏显示实时网速",isOn:Binding(get:{model.preferences.menuBarShowsSpeed ?? true},set:{model.preferences.menuBarShowsSpeed=$0;model.save()}))
                }
                Section("数据与恢复") {
                    LabeledContent("数据位置"){Button("在访达中打开"){NSWorkspace.shared.open(Paths.root)}}
                    LabeledContent("网络设置"){Button("恢复接管前的代理设置"){model.networkRiskAction = .recover}.disabled(model.phase.isBusy || model.working)}
                    Button("打开独立网络恢复工具"){NSWorkspace.shared.open(Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("澄路网络恢复.app"))}
                    Button("打开完整卸载工具",role:.destructive){
                        let configuration=NSWorkspace.OpenConfiguration();configuration.arguments=["--target",Bundle.main.bundleURL.path]
                        NSWorkspace.shared.openApplication(at:Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("澄路卸载.app"),configuration:configuration){_,error in if let error{Task{@MainActor in model.errorMessage=error.localizedDescription}}}
                    }.disabled(model.working || model.guardBusy || model.phase.isBusy)
                    Button("彻底退出并恢复网络",role:.destructive){model.networkRiskAction = .quit}.disabled(model.guardBusy || model.working || model.phase.isBusy)
                    Text("恢复只处理澄路记录的代理、DNS、时区和独立防火墙规则，保留其他软件后续修改的设置。").font(.system(size:12)).foregroundStyle(.secondary)
                }
                Section("关于") {
                    LabeledContent("澄路",value:(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "未知")+" · 开发验证版")
                    Text(model.engineVersion).font(.system(size:11)).foregroundStyle(.secondary).textSelection(.enabled)
                    Link("Mihomo 项目与开源许可",destination:URL(string:"https://github.com/MetaCubeX/mihomo/tree/Meta")!)
                }
            }.formStyle(.grouped).frame(minHeight:620)
            Button("保存设置"){model.save()}.buttonStyle(.borderedProminent)
        }
    }

    private func sectionHeading<Content:View>(_ title:String,subtitle:String,@ViewBuilder action:()->Content)->some View {
        HStack(alignment:.top,spacing:18){VStack(alignment:.leading,spacing:8){Text(title).font(.system(size:25,weight:.semibold));Text(subtitle).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)};Spacer();action()}
    }
    private func emptyState<Content:View>(_ title:String,detail:String,symbol:String,@ViewBuilder action:()->Content)->some View {
        VStack(spacing:16){Image(systemName:symbol).font(.system(size:38,weight:.ultraLight)).foregroundStyle(Style.accent);Text(title).font(.system(size:19,weight:.medium));Text(detail).font(.system(size:13)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth:400);action()}.frame(maxWidth:.infinity).padding(.vertical,70)
    }
}

struct ProfileRow:View {
    @EnvironmentObject var model:AppModel
    let profile:Profile
    @LocalState private var confirmDelete=false
    @LocalState private var showScreening=false
    var body:some View {
        HStack(spacing:16){
            Image(systemName:profile.isSubscription ? "link" : "doc.text").font(.system(size:22,weight:.light)).foregroundStyle(Style.accent).frame(width:44,height:44).background(Style.accent.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
            VStack(alignment:.leading,spacing:6){HStack{Text(profile.name).font(.system(size:15,weight:.semibold));if profile.id == model.preferences.selectedProfileID {Text("当前配置").font(.system(size:10,weight:.medium)).foregroundStyle(Style.accent)}};Text(profile.source + "  ·  " + profile.updatedAt.formatted(date:.abbreviated,time:.shortened)).font(.system(size:11)).foregroundStyle(.secondary)}
            Spacer()
            if model.importBusy{ProgressView().controlSize(.small)}
            Menu {
                Button("检测与筛选节点"){showScreening=true}
                Button("使用这份配置"){Task{await model.switchProtectedProfile(profile)}}
                if profile.isSubscription {Button("更新订阅"){Task{await model.updateProfile(profile)}}}
                Divider();Button("删除配置",role:.destructive){confirmDelete=true}.disabled(model.configurationLocked)
            }label:{Image(systemName:"ellipsis").frame(width:30,height:30)}.menuStyle(.borderlessButton).frame(width:32).disabled((model.phase.isConnected && !model.systemProtectionActive) || model.phase.isBusy || model.importBusy || model.guardBusy).accessibilityLabel("管理 \(profile.name)")
        }.padding(18).background(Style.surface,in:RoundedRectangle(cornerRadius:12)).overlay(RoundedRectangle(cornerRadius:12).stroke(Style.separator,lineWidth:1))
        .confirmationDialog("删除“\(profile.name)”？",isPresented:$confirmDelete,titleVisibility:.visible){Button("删除配置",role:.destructive){model.deleteProfile(profile)}}message:{Text("同时删除本机配置和钥匙串中的订阅地址。")}
        .sheet(isPresented:$showScreening){NodeScreeningView(profile:profile).environmentObject(model)}
    }
}

struct ImportView:View {
    @EnvironmentObject var model:AppModel
    @Environment(\.dismiss) private var dismiss
    @LocalState private var name=""
    @LocalState private var text=""
    @LocalState private var kind=0
    @LocalState private var inlineError:String?
    var body:some View {
        VStack(alignment:.leading,spacing:20){
            HStack{VStack(alignment:.leading,spacing:7){Text("添加你的配置").font(.system(size:24,weight:.semibold));Text("使用你自己的服务商订阅或节点。").font(.system(size:12)).foregroundStyle(.secondary)};Spacer();Button{dismiss()}label:{Image(systemName:"xmark").frame(width:24,height:24)}.buttonStyle(.plain).accessibilityLabel("关闭导入").disabled(model.importBusy)}
            Picker("导入方式",selection:$kind){Text("订阅地址").tag(0);Text("节点 / 配置").tag(1)}.pickerStyle(.segmented)
            VStack(alignment:.leading,spacing:8){Text("名称").font(.system(size:12,weight:.medium));TextField("例如：我的日常线路",text:$name).textFieldStyle(.roundedBorder)}
            if kind == 0 {
                VStack(alignment:.leading,spacing:8){Text("HTTPS 订阅地址").font(.system(size:12,weight:.medium));SecureField("https://…",text:$text).textFieldStyle(.roundedBorder);Text("地址包含访问凭据，只保存到 macOS 钥匙串。").font(.system(size:11)).foregroundStyle(.secondary)}
            } else {
                VStack(alignment:.leading,spacing:8){HStack{Text("节点链接或 Clash/Mihomo 配置").font(.system(size:12,weight:.medium));Spacer();Button("选择文件"){chooseFile()}};TextEditor(text:$text).font(.system(size:12,design:.monospaced)).frame(height:180).padding(5).background(Style.surface,in:RoundedRectangle(cornerRadius:8)).overlay(RoundedRectangle(cornerRadius:8).stroke(Style.separator));Text("支持 SS、VMess、VLESS、Trojan、Hysteria2、SOCKS5，或含 proxies 的 YAML/JSON。仅导入节点，不执行外部配置的规则或系统设置。").font(.system(size:11)).foregroundStyle(.secondary)}
            }
            if let inlineError {Label(inlineError,systemImage:"exclamationmark.circle").font(.system(size:12)).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true)}
            HStack{if model.importBusy{ProgressView().controlSize(.small);Text("正在下载和校验…").font(.system(size:12)).foregroundStyle(.secondary)};Spacer();Button("取消"){dismiss()}.disabled(model.importBusy);Button("保存配置"){Task{inlineError=nil;if await model.addProfile(name:name,text:text,subscription:kind==0){dismiss()}else{inlineError=model.errorMessage;model.errorMessage=nil}}}.buttonStyle(.borderedProminent).disabled(text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || model.importBusy).keyboardShortcut(.defaultAction)}
        }.padding(28).frame(width:570).tint(Style.accent).interactiveDismissDisabled(model.importBusy)
    }
    private func chooseFile(){let panel=NSOpenPanel();panel.allowedContentTypes=[.yaml,.json,.plainText,.data];panel.allowsMultipleSelection=false;if panel.runModal() == .OK,let url=panel.url{do{let attrs=try FileManager.default.attributesOfItem(atPath:url.path);guard (attrs[.size] as? NSNumber)?.intValue ?? 0 <= ProfileImporter.maximumBytes else {throw ChengluError.message("配置文件超过 4 MB。")};text=try String(contentsOf:url,encoding:.utf8);if name.isEmpty{name=url.deletingPathExtension().lastPathComponent}}catch{inlineError="无法读取配置，请确认文件使用 UTF-8 编码且小于 4 MB。"}}}
}
