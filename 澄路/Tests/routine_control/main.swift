import Foundation
@main struct RoutineTests {
 @MainActor static func main()async throws {
  var count=0
  func check(_ value:Bool,_ label:String){precondition(value,label);count+=1;print("PASS "+label)}
  func reject(_ label:String,_ f:()throws->Void){do{try f();fatalError(label)}catch{count+=1;print("PASS "+label)}}
  func envelope(_ action:String)->[String:Any]{["action":"client-control","payload":["action":action]]}
  func validate(_ e:[String:Any],trusted:Bool=true,uid:UInt32=501,console:UInt32=501,owner:UInt32=501,desired:String="protected")throws->[String:Any]{try RoutineControlPolicy.payload(e,uid:uid,console:console,owner:owner,desired:desired,trusted:trusted)}
  for action in RoutineControlPolicy.actions{check(try validate(envelope(action))["uid"] as? UInt32==501,"console identity attached to "+action)}
  reject("unapproved binary rejected"){_ = try validate(envelope("start"),trusted:false)}
  reject("other console rejected"){_ = try validate(envelope("stop"),console:502)}
  reject("other owner preserved"){_ = try validate(envelope("restore"),owner:502)}
  reject("root cannot impersonate granted user"){_ = try validate(envelope("start"),uid:0,console:0)}
  check(try validate(envelope("start"),owner:502,desired:"idle")["uid"] as? UInt32==501,"idle session can be claimed by approved console")
  for action in ["client-control","install-guard","uninstall-guard","quit-guard","shell","engine","installation-status"]{reject("out of scope action rejected: "+action){_ = try validate(envelope(action))}}
  reject("supplied uid rejected"){_ = try validate(["action":"client-control","payload":["action":"stop","uid":0]])}
  reject("envelope fields rejected"){_ = try validate(["action":"client-control","payload":["action":"stop"],"trusted":true])}
  var allowed=false,admins=0,sends=0
  func run()async throws{_ = try await RoutineControlClient.run(["action":"stop"],access:{allowed},send:{_ in sends+=1;return [:]},legacy:{admins+=1;allowed=true;return [:]})}
  try await run();try await run();try await run()
  check(admins==1 && sends==2,"initial setup once; repeated operations reuse authorization")
  do{_ = try await RoutineControlClient.run(["action":"stop"],access:{true},send:{_ in sends+=1;throw ChengluError.message("uncertain")},legacy:{admins+=1;return [:]});fatalError("failure hidden")}catch{}
  check(admins==1 && sends==3,"uncertain mutation never replayed or elevated")
  let status:[String:Any]=["phase":"protected","owner":501,"generation":"test","mixedPort":7890,"exitIPv4":"1.2.3.4"]
  var actions=[String]()
  let result=await ConnectionFollowup.runAsync(uid:501,deepCheck:true,request:{r in actions.append(r["action"] as! String);return r["action"] as? String=="status" ? status:[:]},lookup:{_,_ in "Asia/Shanghai"})
  check(actions==["status","timezone","deep-check"] && result["deepCheckStarted"] as? Bool==true,"authorized connection retains timezone and deep-check followup")
  check(AuthorizationPurpose.text("install-guard").contains("日常操作") && AuthorizationPurpose.text("guard-control",action:"stop").contains("断开线路"),"system prompt explains setup or exact operation")
  print("All \(count) routine authorization checks passed")
 }
}
