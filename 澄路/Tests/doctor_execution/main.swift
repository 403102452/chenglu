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
   check("all 34 checks receive execution outcomes \(connected)",rows.count==34 && rows.allSatisfy{$0.execution != nil})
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
  print("\(count) diagnostic execution checks passed")
 }
}
