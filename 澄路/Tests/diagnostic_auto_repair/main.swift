import Foundation
import Darwin
@main struct AutoRepairTests {
 @MainActor static func main()async {
  guard ProcessInfo.processInfo.environment["CHENGLU_HOME"]?.contains("diagnostic-auto-repair-")==true else{fatalError("isolated home required")}
  var count=0
  func check(_ name:String,_ ok:Bool){precondition(ok,name);count+=1;print("PASS "+name)}
  func row(_ id:String,_ verdict:Diagnostic.Verdict,execution:Diagnostic.Execution = .measured)->Diagnostic {Diagnostic(id:id,title:id,verdict:verdict,detail:"fixture",execution:execution)}
  for scenario in ["dns","persistent","browser","unknown","changed","deep","blocked"] {
   let m=AppModel(startBackgroundTasks:false),p=Profile(id:UUID(),name:"US fixture",source:"fixture",updatedAt:Date(),isSubscription:false)
   m.profiles=[p];m.preferences.selectedProfileID=p.id;m.selectedNode="original line";m.phase = .connected;m.guardStatus.phase="protected";m.guardStatus.generation=UUID().uuidString;m.guardStatusReadable=true
   var rebuilds=0,basics=0,browsers=0,deeps=0,browserRepairs=0
   func report(_ kind:String,_ rows:[Diagnostic]){var r=DoctorReport();r.kind=kind;r.profileID=m.selectedProfile?.id;r.guardGeneration=m.guardStatus.generation;r.items=rows;r.completedAt=Date();m.publishDiagnosticReport(r)}
   let effects=DiagnosticRepairEffects(prepare:{_ in true},rebuild:{model in rebuilds+=1;if scenario=="blocked"{model.errorMessage="fixture authorization required";return false};model.guardStatus.generation=UUID().uuidString;if scenario=="changed"{model.selectedNode="other"};return true},basic:{_ in
    basics+=1
    let fail=["dns","persistent","changed","blocked"].contains(scenario) && (rebuilds==0 || scenario=="persistent")
    report("常规检查",[row("P6",fail ? .fail:.pass),row("L1",.pass),row("L4",.unknown,execution:.unavailable)])
   },browser:{_ in browsers+=1;report("独立浏览器实测",[row("L6",scenario=="browser" ? .fail:.pass),row("L7",.unknown,execution:.inconclusive)])},deep:{_ in deeps+=1;report("一分钟深度检查",[row("L3",scenario=="deep" && rebuilds==0 ? .fail:.pass)])},refresh:{_ in},browserRepair:{_ in browserRepairs+=1})
   await m.resolveDiagnostics(effects:effects)
   check(scenario+" releases busy state",!m.diagnosticRepairBusy)
   switch scenario {
   case "dns":check("DNS actually rebuilt then retested",rebuilds==1 && basics==2 && browsers==1 && deeps==1 && m.diagnosticRepairDetail.contains("已自动修复并复测通过：P6") && m.diagnostics.first{$0.id=="P6"}?.verdict == .pass)
   case "persistent":check("persistent fault bounded to one rebuild and remains failed",rebuilds==1 && basics==2 && m.diagnostics.first{$0.id=="P6"}?.verdict == .fail && m.diagnosticRepairDetail.contains("仍有项目"))
   case "browser":check("confirmed WebRTC issue prepares browser repair without reconnect",rebuilds==0 && browserRepairs==1)
   case "unknown":check("unavailable and inconclusive evidence never trigger setting changes",rebuilds==0 && browserRepairs==0 && m.diagnostics.first{$0.id=="L7"}?.verdict == .unknown)
   case "changed":check("line change aborts instead of testing different line",rebuilds==1 && basics==1 && browsers==0 && m.diagnosticRepairDetail.contains("未完成"))
   case "deep":check("observed DNS bypass rebuilds and reruns all stages",rebuilds==1 && basics==2 && browsers==2 && deeps==2 && m.diagnostics.first{$0.id=="L3"}?.verdict == .pass)
   default:check("authorization failure stops without claiming repair success",rebuilds==1 && basics==1 && browsers==0 && m.diagnosticRepairDetail.contains("fixture authorization required"))
   }
   if scenario != "changed" {check(scenario+" preserves original selected line",m.selectedNode=="original line")}
  }
  check("working line remains distinct from browser failure",DiagnosticRepairPolicy.lineSummary([row("L1",.pass),row("L6",.fail)]).contains("出口连通检查通过"))
  check("IP reputation and optional profile never trigger network rebuild",DiagnosticRepairPolicy.networkFailures([row("P7",.warning),row("reputation",.fail),row("P1",.unknown,execution:.inconclusive)]).isEmpty)
  let challenged=NodeScreeningPolicy.evaluate(id:"line",name:"US",addresses:Array(repeating:"99.49.253.120",count:3),country:"US",latencies:[0.1,0.1,0.2],targetStatus:403,challenge:true)
  check("403 does not negate working fixed exit or invent reputation pass",challenged.lineVerdict == .passed && challenged.verdict == .unknown)
  print("\(count) automatic repair checks passed; no real network changes")
 }
}
