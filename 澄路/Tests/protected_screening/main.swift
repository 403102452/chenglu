import Foundation

var checks=0
func check(_ label:String,_ value:Bool){precondition(value,label);checks+=1;print("PASS "+label)}
func rejects(_ label:String,_ body:()throws->Void){do{try body();fatalError(label)}catch{checks+=1;print("PASS "+label)}}
let now=Date(),profile=UUID(),source=NodeScreeningPolicy.digest(Data("fixture".utf8)),job=UUID()
var session=try ProtectedScreeningSession(id:job.uuidString,profileID:profile.uuidString,sourceDigest:source,now:now)
func response(job:UUID=job,profileID:UUID=profile,digest:String=source,date:Date=now,target:ScreeningTarget = .claude)throws->[String:Any] {
    let report=NodeScreeningReport(profileID:profileID,sourceDigest:digest,target:target,measuredAt:date,results:[])
    return ["jobID":job.uuidString,"running":false,"report":try JSONSerialization.jsonObject(with:JSONEncoder().encode(report))]
}
_ = try session.validate(response(),now:now);check("current job accepts its bound report",true)
rejects("other job cannot read result"){try session.require(UUID().uuidString)}
rejects("missing job cannot operate current worker"){try session.require(nil)}
rejects("old worker output cannot replace current result"){_ = try session.validate(response(job:UUID()),now:now)}
rejects("wrong profile rejected"){_ = try session.validate(response(profileID:UUID()),now:now)}
rejects("changed source rejected"){_ = try session.validate(response(digest:String(repeating:"a",count:64)),now:now)}
rejects("wrong target rejected"){_ = try session.validate(response(target:.chatgpt),now:now)}
rejects("previous report with reused job ID rejected"){_ = try session.validate(response(date:now.addingTimeInterval(-1)),now:now)}
rejects("future report rejected"){_ = try session.validate(response(date:now.addingTimeInterval(1)),now:now)}
rejects("missing terminal report rejected"){_ = try session.validate(["jobID":job.uuidString,"running":false])}
// Same authorization operation used by daemon status/cancel, before touching a worker.
let stale=UUID().uuidString
rejects("stale cancel cannot change active session"){try session.require(stale);session.cancel()}
check("active job survives stale cancellation",!session.cancelled)
try session.require(job.uuidString);session.cancel();session.cancel()
check("matching cancellation is idempotent",session.cancelled)
check("accepted job retains required cleanup",session.cleanupPending)
session.didCleanup();session.cancel();session.didCleanup()
check("repeated cancel after restoration cannot reapply PF",!session.cleanupPending)
rejects("late successful result after cancellation rejected"){_ = try session.validate(response(),now:now)}
var events=[String]()
enum FixtureError:Error{case setup,probe,cleanup}
let value=try ClosedResolution.run(open:{events.append("open")},resolve:{events.append("resolve");return 42},close:{events.append("close")})
check("successful bootstrap closes before returning",value==42 && events==["open","resolve","close"])
events=[]
rejects("partly failed setup withdraws resolver permission"){
    let _:Int=try ClosedResolution.run(open:{events.append("open");throw FixtureError.setup},resolve:{events.append("resolve");return 0},close:{events.append("close")})
}
check("failed setup never resolves and still closes",events==["open","close"])
events=[]
rejects("resolution failure closes exception"){
    let _:Int=try ClosedResolution.run(open:{events.append("open")},resolve:{events.append("resolve");throw FixtureError.probe},close:{events.append("close")})
}
check("resolution error preserves cleanup order",events==["open","resolve","close"])
events=[]
rejects("cleanup failure cannot return successful addresses"){
    _ = try ClosedResolution.run(open:{events.append("open")},resolve:{events.append("resolve");return 42},close:{events.append("close");throw FixtureError.cleanup})
}
check("no successful return or duplicate cleanup after cleanup failure",events==["open","resolve","close"])
for phase in ["preactivation","blocked"]{check("selection allowed with protection retained: "+phase,ScreeningInteractionPolicy.canSelect(storageWritable:true,busy:false,active:true,phase:phase))}
for phase in ["protected","paused","starting","recovering","restoring"]{check("selection locked during active state: "+phase,!ScreeningInteractionPolicy.canSelect(storageWritable:true,busy:false,active:true,phase:phase))}
check("read-only store cannot select",!ScreeningInteractionPolicy.canSelect(storageWritable:false,busy:false,active:true,phase:"blocked"))
check("in-flight scan cannot select",!ScreeningInteractionPolicy.canSelect(storageWritable:true,busy:true,active:true,phase:"blocked"))
check("idle selection allowed",ScreeningInteractionPolicy.canSelect(storageWritable:true,busy:false,active:false,phase:"idle"))
print("\(checks) protected screening lifecycle checks passed; no PF, DNS or host network mutations")

// Execute the production daemon restart transaction with isolated effects.
for failure in ["none","block","connections","states","stop","interface","persist","start"] {
    var trace=[String](),bound="en0",launched=false
    func step(_ name:String)throws{trace.append(name);if failure==name{throw FixtureError.setup}}
    do {
        try ProtectedCoreRestart.run(block:{try step("block")},closeConnections:{try step("connections")},clearStates:{try step("states")},stop:{try step("stop")},interface:{try step("interface");return "en7"},persist:{value in try step("persist");bound=value},start:{try step("start");launched=true})
        check("network replacement uses current physical interface",failure=="none" && bound=="en7" && launched)
    }catch{check("restart failure never launches a replacement: "+failure,!launched)}
    let order=["block","connections","states","stop","interface","persist","start"]
    let expected=failure=="none" ? order : Array(order.prefix((order.firstIndex(of:failure) ?? 0)+1))
    check("closed restart ordering: "+failure,trace==expected)
}
print("\(checks) total protected lifecycle and interface recovery checks passed")
