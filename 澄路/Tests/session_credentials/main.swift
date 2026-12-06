import Foundation

enum FixtureError:Error{case denied}
let cache=SessionCredentials(),id=UUID(),other=UUID()
var calls=0,count=0
func check(_ name:String,_ pass:Bool){precondition(pass,name);count+=1;print("PASS "+name)}
func denied(_ name:String,_ body:()throws->Void){do{try body();fatalError(name)}catch{count+=1;print("PASS "+name)}}
denied("denied Keychain read is never cached"){_ = try cache.read(id,allowInteraction:false){calls+=1;throw FixtureError.denied}}
let value=try cache.read(id,allowInteraction:true){calls+=1;return "fixture-token"}
check("explicit permission reads actual credential",value=="fixture-token" && calls==2)
for _ in 0..<5 {_ = try cache.read(id,allowInteraction:false){calls+=1;throw FixtureError.denied}}
check("silent follow-up calls reuse approved session credential",calls==2)
_ = try cache.read(id,allowInteraction:true){calls+=1;return "unexpected"}
check("repeated explicit clicks do not prompt again",calls==2)
denied("another credential still requires its own access"){_ = try cache.read(other,allowInteraction:false){throw FixtureError.denied}}
denied("new process session cannot inherit permission"){_ = try SessionCredentials().read(id,allowInteraction:false){throw FixtureError.denied}}
try cache.write("rotated",for:id){}
check("successful persistence replaces in-memory value",try cache.read(id,allowInteraction:false){throw FixtureError.denied}=="rotated")
denied("failed persistence does not create approved cache"){try cache.write("bad",for:other){throw FixtureError.denied}}
cache.remove(id){}
denied("credential deletion clears cached value"){_ = try cache.read(id,allowInteraction:false){throw FixtureError.denied}}
let waiting=SessionCredentials(),started=DispatchSemaphore(value:0),finish=DispatchSemaphore(value:0),done=DispatchSemaphore(value:0)
DispatchQueue.global().async {
 _ = try! waiting.read(id,allowInteraction:true){started.signal();finish.wait();return "approved"};done.signal()
}
precondition(started.wait(timeout:.now()+2) == .success)
let at=Date()
denied("background read never blocks on a pending password dialog"){_ = try waiting.read(id,allowInteraction:false){fatalError("must not start another read")}}
check("background read returns immediately",Date().timeIntervalSince(at)<0.5)
finish.signal();precondition(done.wait(timeout:.now()+2) == .success)
check("read succeeds after pending permission completes",try waiting.read(id,allowInteraction:false){throw FixtureError.denied}=="approved")
print("\(count) credential-session regression checks passed")
let bounded=BoundedCredentialRead(),releaseRead=DispatchSemaphore(value:0),finishedRead=DispatchSemaphore(value:0),boundedDone=DispatchSemaphore(value:0)
Task.detached {
    let began=Date()
    do {_ = try await bounded.read(id,timeout:0.05){releaseRead.wait();finishedRead.signal();return "late-approved"};fatalError("hung read must time out")}
    catch {precondition(error is CredentialReadWait)}
    check("blocked system read returns control to UI",Date().timeIntervalSince(began)<1)
    do {_ = try await bounded.read(id,timeout:0.05){fatalError("duplicate system read")};fatalError("pending read must reject duplicate")}
    catch {precondition(error is CredentialReadWait)}
    check("retries do not accumulate password dialogs",true)
    releaseRead.signal();precondition(finishedRead.wait(timeout:.now()+1) == .success)
    try? await Task.sleep(nanoseconds:20_000_000)
    let result=try! await bounded.read(id,timeout:1){"cached-approved"}
    check("late completion allows subsequent credential reuse",result=="cached-approved")
    do {_ = try await bounded.read(other,timeout:1){throw FixtureError.denied};fatalError("denial must propagate")}
    catch {precondition(error is FixtureError)}
    check("system denial returns without becoming timeout",true)
    print("\(count) credential-session checks including bounded system reads passed")
    boundedDone.signal()
}
precondition(boundedDone.wait(timeout:.now()+4) == .success)
