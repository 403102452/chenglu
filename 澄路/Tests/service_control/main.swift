import Foundation

let identity=ServiceComponentIdentity(helper:Data("helper".utf8),engine:Data("engine".utf8))
let current:[String:Any]=["phase":"idle","serviceExecutableDigest":identity.helper,"serviceEngineDigest":identity.engine]
let stale:[String:Any]=["phase":"idle","serviceExecutableDigest":"old","serviceEngineDigest":"old"]
var passed=0
func expect(_ condition:Bool,_ label:String){if !condition{fatalError(label)};passed+=1;print("PASS",label)}
for initial in [nil,stale,current] {
    var status=initial,installs=0,controls=0
    try ServiceControlPreparation.run(identity:identity,status:{status},install:{installs+=1;status=current},control:{controls+=1})
    expect(controls==1 && installs==(initial?["serviceExecutableDigest"] as? String==identity.helper ? 0:1),"prepare and control share one invocation")
}
var mutations=0
func failure(_ label:String,_ run:()throws->Void){do{try run();fatalError("Expected failure: "+label)}catch{expect(mutations==0,label)}}
failure("active mismatched backend never replaced") {
    try ServiceControlPreparation.run(identity:identity,status:{["phase":"protected"]},install:{mutations+=1},control:{mutations+=1})
}
failure("installation failure never starts connection") {
    try ServiceControlPreparation.run(identity:identity,status:{nil},install:{throw ChengluError.message("install failed")},control:{mutations+=1})
}
for after in [nil,stale,["phase":"protected"]] {
    var reads=0
    failure("unverified installation never starts connection") {
        try ServiceControlPreparation.run(identity:identity,status:{reads+=1;return reads==1 ? stale:after},install:{},control:{mutations+=1})
    }
}
var calls=0
failure("failed mutation is not retried") {
    try ServiceControlPreparation.run(identity:identity,status:{current},install:{mutations+=1},control:{calls+=1;throw ChengluError.message("uncertain")})
}
expect(calls==1,"one mutation attempt even with uncertain outcome")
print("\(passed) service preparation checks passed")

let connected:[String:Any]=["phase":"protected","owner":501,"generation":"session-a","mixedPort":7890,"exitIPv4":"1.2.3.4"]
var actions=[String]()
let result=ConnectionFollowup.run(uid:501,deepCheck:true,request:{req in
    let action=req["action"] as! String;actions.append(action)
    if action=="status"{return connected}
    expect(req["expectedGeneration"] as? String=="session-a","followup pinned to original session")
    expect(req["uid"] as? UInt32==501,"followup retains owner")
    return [:]
},lookup:{port,ip in expect(port==7890 && ip=="1.2.3.4","lookup bound to confirmed proxy and IP");return "Asia/Shanghai"})
expect(actions==["status","timezone","deep-check"] && result["deepCheckStarted"] as? Bool==true,"automatic steps run in original authorization")
for invalid in [["phase":"idle"],["phase":"protected","owner":502],["phase":"protected","owner":501,"generation":"session-a","mixedPort":80,"exitIPv4":"1.2.3.4"]] as [[String:Any]] {
    var calls=0
    _ = ConnectionFollowup.run(uid:501,deepCheck:true,request:{_ in calls+=1;return invalid},lookup:{_,_ in fatalError("Invalid session must not query")})
    expect(calls==1,"invalid connection does not mutate or query")
}
actions=[]
let changed=ConnectionFollowup.run(uid:501,deepCheck:true,request:{req in
    let action=req["action"] as! String;actions.append(action)
    if action=="status"{return connected};throw ChengluError.message("generation changed")
},lookup:{_,_ in "Asia/Shanghai"})
expect(changed["timezone"]==nil && changed["deepCheckStarted"] as? Bool==false,"changed session cannot claim followup success")
expect(actions==["status","timezone","deep-check"],"failed followups never retry")
actions=[]
_ = ConnectionFollowup.run(uid:501,deepCheck:false,request:{req in let action=req["action"] as! String;actions.append(action);return action=="status" ? connected:[:]},lookup:{_,_ in throw ChengluError.message("lookup unavailable")})
expect(actions==["status"],"failed lookup never changes timezone; disabled deep check stays off")
print("\(passed) total single-authorization checks passed")
