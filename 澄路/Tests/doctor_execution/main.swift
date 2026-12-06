import Foundation
@main struct DoctorExecutionTests {
 static func main() throws {
  var count=0
  func check(_ title:String,_ value:Bool){precondition(value,title);count+=1;print("PASS "+title)}
  check("current console can diagnose unowned idle service",DoctorExecutionPolicy.permitsRead(peer:501,owner:0,console:501))
  check("owner can read own session",DoctorExecutionPolicy.permitsRead(peer:501,owner:501,console:501))
  check("other active owner stays private",!DoctorExecutionPolicy.permitsRead(peer:501,owner:502,console:501))
  check("background user cannot read idle service",!DoctorExecutionPolicy.permitsRead(peer:502,owner:0,console:501))
  check("missing console cannot authorize",!DoctorExecutionPolicy.permitsRead(peer:501,owner:0,console:0))
  for connected in [false,true] {
   let rows=DoctorExecutionPolicy.finish(DoctorCatalog.initial(),connected:connected,backendIssue:"测试后台无法访问")
   check("all network checks receive execution outcomes \(connected)",rows.count==29 && rows.allSatisfy{$0.execution != nil})
   check("unexecuted checks never become green \(connected)",rows.allSatisfy{$0.verdict == .unknown})
   check("no generic placeholder remains \(connected)",rows.allSatisfy{!$0.detail.contains("尚未取得该项")})
   check("browser checks stay separate \(connected)",rows.filter{["L5","L6"].contains($0.id)}.allSatisfy{$0.execution == .separateTest})
   check("unimplemented observer explicitly unavailable \(connected)",rows.first{$0.id=="L4"}?.execution == .unavailable)
   check("backend failures explain cause \(connected)",rows.first{$0.id=="E2"}?.detail.contains("测试后台无法访问")==true)
  }
  var observed=DoctorCatalog.initial()[0];observed.execution = .measured;observed.verdict = .pass;observed.detail="actual OS observation"
  check("finalization preserves measured evidence",DoctorExecutionPolicy.finish([observed],connected:false,backendIssue:"")[0].detail==observed.detail)
  var legacy=try JSONSerialization.jsonObject(with:JSONEncoder().encode(observed)) as! [String:Any];legacy.removeValue(forKey:"execution")
  let old=try JSONDecoder().decode(Diagnostic.self,from:JSONSerialization.data(withJSONObject:legacy))
  check("old reports still decode without fabricated execution",old.execution==nil && old.verdict == .pass)
  check("new outcomes survive saving",try JSONDecoder().decode(Diagnostic.self,from:JSONEncoder().encode(observed)).execution == .measured)
  let business=Diagnostic(id:"E9",title:"后台",verdict:.warning,detail:"业务服务",group:"服务")
  let network=Diagnostic(id:"L6",title:"浏览器隐私",verdict:.fail,detail:"绕行",group:"浏览器")
  var report=DoctorReport();report.items=[business,network]
  check("history hides business rows but retains privacy failure",report.networkItems.map(\.id)==["L6"] && report.problems==1)
  check("history source evidence retained",report.items.count==2)
  let since=Date(),profile=UUID()
  var basic=DoctorReport();basic.profileID=profile;basic.guardGeneration="session";basic.completedAt=Date()
  basic.items=[Diagnostic(id:"P1",title:"规则",verdict:.unknown,detail:"缺少完整证据"),Diagnostic(id:"L7",title:"系统 IPv6",verdict:.unknown,detail:"仅规则读回")]
  var browser=basic;browser.id="browser";browser.kind="独立浏览器实测"
  browser.items=[Diagnostic(id:"L7",title:"浏览器 IPv6",verdict:.fail,detail:"实际泄漏")]
  var deep=basic;deep.id="deep";deep.kind="一分钟深度检查"
  deep.items=[Diagnostic(id:"L7",title:"物理接口 IPv6",verdict:.unknown,detail:"探针无响应"),Diagnostic(id:"L9",title:"观察",verdict:.info,detail:"窗口完成")]
  let merged=DiagnosticResolution.combined([deep,browser,basic],since:since,profileID:profile,generation:"session")!
  check("independent physical probe cannot hide browser leak",merged.items.first{$0.id=="L7"}?.verdict == .fail && merged.items.first{$0.id=="deep-ipv6"}?.verdict == .unknown)
  check("rule evidence is never promoted by unrelated tests",merged.items.first{$0.id=="P1"}?.verdict == .unknown && merged.passed==0)
  check("summary counts unresolved and informational separately",merged.problems==1 && merged.unknown==2 && merged.informational==1)
  var stale=browser;stale.startedAt=since.addingTimeInterval(-10)
  check("previous run cannot fill missing browser test",DiagnosticResolution.combined([stale,basic],since:since,profileID:profile,generation:"session")!.problems==0)
  var foreign=browser;foreign.guardGeneration="old"
  check("other connection cannot enter current report",DiagnosticResolution.combined([foreign,basic],since:since,profileID:profile,generation:"session")!.items.count==2)
  foreign=browser;foreign.profileID=UUID()
  check("other profile cannot enter current report",DiagnosticResolution.combined([foreign,basic],since:since,profileID:profile,generation:"session")!.items.count==2)
  foreign=browser;foreign.completedAt=nil
  check("unfinished stage cannot enter report",DiagnosticResolution.combined([foreign,basic],since:since,profileID:profile,generation:"session")!.items.count==2)
  check("missing baseline prevents fabricated summary",DiagnosticResolution.combined([browser,deep],since:since,profileID:profile,generation:"session")==nil)
  check("missing session cannot combine evidence",DiagnosticResolution.combined([basic],since:since,profileID:profile,generation:nil)==nil)
  check("information has no repair action",!DiagnosticResolution.needsAction(deep.items[1]))
  check("unknown counts as actionable",DiagnosticResolution.needsAction(basic.items[0]))
  let dns=Diagnostic(id:"P6",title:"DNS",verdict:.warning,detail:"系统 DNS 指向本机防护解析器",execution:.measured)
  check("configured DNS does not ask to switch mode",SetupGuidance.diagnostic(dns).action == .help && SetupGuidance.diagnostic(dns).detail.contains("独立 DNS"))
  check("unconfigured DNS offers real repair",SetupGuidance.diagnostic(Diagnostic(id:"P6",title:"DNS",verdict:.fail,detail:"未设置",execution:.measured)).action == .diagnosticRepair)
  let probe=Diagnostic(id:"L2",title:"探针",verdict:.fail,detail:"真实绕行",execution:.measured)
  check("successful bypass keeps repair entry",SetupGuidance.diagnostic(probe).action == .diagnosticRepair)
  check("browser policy offers installation",SetupGuidance.diagnostic("P7").action == .browserInstall)
  var incomplete=basic;incomplete.items.append(Diagnostic(id:"L5",title:"浏览器",verdict:.unknown,detail:"尚未检测"))
  let failed=DiagnosticResolution.combined([incomplete],since:since,profileID:profile,generation:"session",stageFailures:["独立浏览器实测":"浏览器未回传，请保持检测页开启"])!
  check("failed stage keeps actionable cause in saved report",failed.items.first{$0.id=="L5"}?.execution == .blocked && failed.items.first{$0.id=="L5"}?.detail.contains("请保持检测页开启")==true)
  let inconclusive=Diagnostic(id:"L6",title:"WebRTC",verdict:.unknown,detail:"无候选",execution:.inconclusive)
  check("completed evidence limits are separate from user settings",DiagnosticResolution.isLimitation(inconclusive) && !DiagnosticResolution.needsUserAction(inconclusive) && inconclusive.statusTitle=="已结束 · 未验证")
  let realFailure=Diagnostic(id:"L6",title:"WebRTC",verdict:.fail,detail:"实际绕行",execution:.inconclusive)
  check("failure cannot be hidden in limitations",DiagnosticResolution.needsUserAction(realFailure) && !DiagnosticResolution.isLimitation(realFailure))
  let reused=DiagnosticResolution.preservingRecentEvidence(basic,history:[browser],now:Date())
  check("regular checks retain recent browser failure on same session",reused.items.first{$0.id=="L7"}?.verdict == .fail)
  foreign=browser;foreign.guardGeneration="another-session"
  check("ordinary check cannot borrow old connection evidence",DiagnosticResolution.preservingRecentEvidence(basic,history:[foreign],now:Date()).items.first{$0.id=="L7"}?.verdict == .unknown)
  let terminal=BrowserDiagnosticPolicy.failure(startedAt:Date(),profileID:profile,generation:"session",reason:"回传超时")
  let changed=DiagnosticResolution.applying(terminal,to:reused)
  check("new failed browser attempt replaces old success or failure with its real outcome",changed.items.first{$0.id=="L7"}?.execution == .blocked && changed.items.first{$0.id=="L7"}?.detail=="回传超时")
  let missingRule=DiagnosticResolution.ruleEvidence(readable:true,connected:true,anchor:true,ipv6:false,failClosed:true)
  check("known missing rule is actionable failure, never a hidden evidence limit",missingRule.verdict == .fail && DiagnosticResolution.needsUserAction(missingRule))
  check("unreadable rules require retry",DiagnosticResolution.ruleEvidence(readable:false,connected:true,anchor:false,ipv6:false,failClosed:false).execution == .blocked)
  check("partial rule readback cannot be treated as a completed limitation",DiagnosticResolution.ruleEvidence(readable:true,connected:true,anchor:true,ipv6:nil,failClosed:true).execution == .blocked)
  check("present rules still do not fabricate full execution proof",DiagnosticResolution.ruleEvidence(readable:true,connected:true,anchor:true,ipv6:true,failClosed:true).execution == .inconclusive)
  print("\(count) diagnostic execution checks passed")
 }
}
