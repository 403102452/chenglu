import SwiftUI
import AppKit
import Foundation

struct DiagnosticFixtureView:View {
 @ObservedObject var model:AppModel
 var body:some View {
  ScrollView {
   VStack(alignment:.leading,spacing:20) {
    Text("安全检查 · 待处理项目").font(.title2.bold())
    BrowserDiagnosticFollowup().environmentObject(model)
    DiagnosticGroupSection(groupName:"需要设置",items:model.diagnostics.filter(DiagnosticResolution.needsUserAction),onQuickFix:{_ in},actionDisabled:model.diagnosticActionsDisabled)
    DiagnosticGroupSection(groupName:"检测范围与缺少的证据",items:model.diagnostics.filter(DiagnosticResolution.isLimitation),onQuickFix:{_ in},actionDisabled:model.diagnosticActionsDisabled)
   }.padding(24)
  }.frame(width:1000,height:850).background(Style.background)
 }
}
@main struct DiagnosticWorkflowUI {
 @MainActor static func main() {
  guard ProcessInfo.processInfo.environment["CHENGLU_HOME"]?.contains("diagnostic-workflow-ui-")==true else{fatalError("isolated home required")}
  let app=NSApplication.shared;app.setActivationPolicy(.accessory)
  _ = app.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),with:NSNumber(value:true),with:"AXEnhancedUserInterface")
  let model=AppModel(startBackgroundTasks:false),profile=Profile(id:UUID(),name:"隔离浏览器验收",source:"fixture",updatedAt:Date(),isSubscription:false)
  model.profiles=[profile];model.preferences.selectedProfileID=profile.id;model.phase = .connected;model.guardStatus.phase="protected"
  model.browserRepairAwaitingInstall=true;model.browserRepairDetail="2/3 安装文件已准备，等待 macOS 确认。"
  model.browserCheckProgress="上次检测已结束，浏览器保护设置需要处理。"
  let rows=[Diagnostic(id:"P7",title:"本次浏览器的 WebRTC 限制设置",verdict:.warning,detail:"尚未读到限制策略。",group:"浏览器",execution:.measured),BrowserDiagnosticPolicy.webrtc([],state:"complete",expected:"8.8.8.8",unchanged:true),BrowserDiagnosticPolicy.ipv6("",unchanged:true,blocked:true)]
  var report=DoctorReport();report.kind="独立浏览器实测";report.profileID=profile.id;report.completedAt=Date();report.items=rows
  model.doctorReports=[report];model.currentReportID=report.id;model.diagnostics=rows
  let window=NSWindow(contentRect:NSRect(x:80,y:100,width:1000,height:850),styleMask:[.titled],backing:.buffered,defer:false)
  window.title="澄路安全检查隔离验收";window.contentView=NSHostingView(rootView:DiagnosticFixtureView(model:model));window.orderFront(nil)
  func elements()->[AccessibleNode] {
   var found=[AccessibleNode](),seen=Set<ObjectIdentifier>()
   func walk(_ value:Any){guard let object=value as? NSObject,seen.insert(ObjectIdentifier(object)).inserted else{return};let node=AccessibleNode(object:object);found.append(node);for child in node.attribute("AXChildren") as? [Any] ?? []{walk(child)};if let view=value as? NSView{for child in view.subviews{walk(child)}}}
   walk(window);return found
  }
  func strings()->[String]{elements().compactMap{$0.accessibilityLabel()} + elements().compactMap{$0.accessibilityValue() as? String}}
  func element(_ id:String)->AccessibleNode?{elements().first{$0.accessibilityIdentifier()==id}}
  var checks=0
  func check(_ name:String,_ ok:Bool){guard ok else{print("FAIL "+name);print(strings().joined(separator:"\n"));exit(1)};checks+=1;print("PASS "+name)}
  Task{@MainActor in
   try? await Task.sleep(nanoseconds:600_000_000)
   check("install workflow exposes enabled continue action",element("browser-repair-resume")?.isAccessibilityEnabled()==true)
   check("progress and waiting step remain visible",element("browser-repair-progress") != nil && element("browser-check-progress") != nil)
   check("installation instructions include actual readback requirement",strings().contains{$0.contains("客户端会读回策略")})
   check("completed inconclusive tests no longer look pending",strings().contains{$0=="已结束 · 未验证"} && !strings().contains{$0=="结果待确认"})
   check("real configuration problem still has a repair action",strings().contains{$0=="安装浏览器保护"})
   let folder=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent(".local-release/diagnostic-workflow-ui")
   try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
   if let view=window.contentView,let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) {view.layoutSubtreeIfNeeded();view.cacheDisplay(in:view.bounds,to:bitmap);if let data=bitmap.representation(using:.png,properties:[:]){try? data.write(to:folder.appendingPathComponent("waiting-install.png"))}}
   model.diagnosticRepairBusy=true
   try? await Task.sleep(nanoseconds:200_000_000)
   check("running repair locks duplicate resume",element("browser-repair-resume")?.isAccessibilityEnabled()==false)
   model.browserRepairAwaitingInstall=false
   try? await Task.sleep(nanoseconds:200_000_000)
   check("completed report stays available while another check runs",elements().contains{$0.accessibilityLabel()=="查看本次报告" && $0.isAccessibilityEnabled()})
   check("running check disables duplicate browser measurement",elements().contains{$0.accessibilityLabel()=="重新实测" && !$0.isAccessibilityEnabled()})
   model.diagnosticRepairBusy=false;model.browserRepairAwaitingInstall=false;model.browserRepairDetail="复测已结束，结果已刷新。"
   try? await Task.sleep(nanoseconds:200_000_000)
   check("completed step removes stale install continuation",element("browser-repair-resume")==nil && element("browser-repair-start")?.isAccessibilityEnabled()==true)
   window.contentView=NSHostingView(rootView:DiagnosticEntryCards().environmentObject(model).padding(24).frame(width:1000,height:850).background(Style.background))
   model.working=false;model.activeDiagnostic=nil
   try? await Task.sleep(nanoseconds:300_000_000)
   check("four distinct execution locations visible",DiagnosticExperience.allCases.allSatisfy{kind in strings().contains{$0.contains(kind.location)}})
   check("line check opens its own node workflow",elements().first{$0.accessibilityLabel()=="查看线路体检"}?.accessibilityPerformPress()==true && model.requestedScreeningProfile?.id==profile.id)
   model.requestedScreeningProfile=nil;model.working=true;model.activeDiagnostic = .browser
   try? await Task.sleep(nanoseconds:300_000_000)
   check("browser progress does not masquerade as basic or deep check",strings().contains("浏览器检测中…") && strings().contains("检查本机设置") && !strings().contains("基础检查中…") && !strings().contains("深度检查中…"))
   check("active task explicitly names browser",strings().contains("正在进行：浏览器隐私检查"))
   model.activeDiagnostic = .deep;model.deepCheckProgress="正在观察物理接口，约 48 秒后完成…"
   try? await Task.sleep(nanoseconds:300_000_000)
   check("deep countdown remains in client with distinct state",strings().contains("深度检查中…") && strings().contains(model.deepCheckProgress) && !strings().contains("浏览器检测中…"))
   model.activeDiagnostic = .basic
   try? await Task.sleep(nanoseconds:300_000_000)
   check("basic state does not show stale deep countdown",strings().contains("基础检查中…") && !strings().contains(model.deepCheckProgress))
   model.activeDiagnostic=nil;model.working=false
   try? await Task.sleep(nanoseconds:200_000_000)
   if let view=window.contentView,let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) {view.layoutSubtreeIfNeeded();view.cacheDisplay(in:view.bounds,to:bitmap);if let data=bitmap.representation(using:.png,properties:[:]){try? data.write(to:folder.appendingPathComponent("four-checks.png"))}}
   print("\(checks) native diagnostic workflow UI checks passed; no real install, browser or network actions")
   window.orderOut(nil);exit(0)
  }
  app.run()
 }
}
