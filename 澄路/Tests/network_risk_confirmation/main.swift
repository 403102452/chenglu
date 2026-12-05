import Foundation

@MainActor
final class Fixture {
    var processes:[ManagedProcess]=[]
    var listCalls=0
    var failLists:Set<Int>=[]
    var exits:[String]=[]
    var unknown:Set<String>=[]
    var stubborn=false
    var exitError=false
    var clock:TimeInterval=0
    var beforeList:((Int)->Void)?
    var afterExit:((ManagedProcess)->Void)?
    var pauseList:CheckedContinuation<Void,Never>?
    var suspendList=false
    var dependencies:NetworkRiskConfirmationModel.Dependencies {
        .init(list:{
            self.listCalls+=1
            if self.suspendList {await withCheckedContinuation{self.pauseList=$0}}
            self.beforeList?(self.listCalls)
            if self.failLists.contains(self.listCalls){throw ChengluError.message("synthetic inspection denied")}
            return self.processes
        },requestExit:{p in
            if self.exitError{throw ChengluError.message("synthetic signal denied")}
            self.exits.append(p.id)
            if !self.stubborn{self.processes.removeAll{$0==p}}
            self.afterExit?(p)
        },state:{p in
            if self.unknown.contains(p.id){return .unknown}
            return self.processes.contains(p) ? .running:.ended
        },sleep:{self.clock+=0.1;try Task.checkCancellation()},now:{self.clock})
    }
}

@main
struct RiskTests {
    @MainActor static func main() async throws {
        var count=0
        func check(_ name:String,_ value:Bool)throws {
            guard value else{throw ChengluError.message("FAIL "+name)}
            count+=1;print("PASS "+name)
        }
        func process(_ pid:Int32,_ kind:String="Claude 桌面端",version:Int32=1,path:String="/fixture/Claude")->ManagedProcess {
            ManagedProcess(pid:pid,uid:501,unique:UInt64(pid),version:version,startedSeconds:1,startedMicroseconds:0,executable:path,kind:kind,script:nil)
        }
        let desktop=process(301),cowork=process(302,"Claude Cowork"),code=process(303,"Claude Code"),node=process(304,"Claude Code (Node)")
        do {
            let f=Fixture();f.processes=[desktop,cowork,code,node];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies)
            try check("no confirmation before initial inspection",!(await m.confirm()) && f.listCalls==0)
            await m.refresh()
            try check("desktop and Cowork default selected",m.selected==Set([desktop.id,cowork.id]))
            try check("Code and its Node host default unselected",!m.selected.contains(code.id) && !m.selected.contains(node.id))
            try check("reviewed selected processes close before network authorization",await m.confirm())
            try check("no terminal or unselected Code signal",f.exits==[desktop.id,cowork.id] && f.processes==[code,node])
            try check("initial preflight and postflight scans performed",f.listCalls==3)
        }
        do {
            let f=Fixture();f.failLists=[1];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies)
            await m.refresh();try check("initial scan denial disables confirmation",!(await m.confirm()) && !m.ready && f.exits.isEmpty)
            f.failLists=[];await m.refresh();try check("explicit retry recovers from scan denial",(await m.confirm()) && m.ready)
        }
        do {
            let f=Fixture();f.processes=[desktop];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            f.failLists=[2];try check("failed fresh scan cannot use old snapshot",!(await m.confirm()) && !m.ready && f.exits.isEmpty)
        }
        do {
            let f=Fixture();f.processes=[desktop];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            f.processes.append(cowork)
            try check("new process requires second explicit confirmation",!(await m.confirm()) && f.exits.isEmpty)
            try check("new Cowork defaults to exit but is not auto signalled",m.selected.contains(cowork.id))
            try check("second confirmation may close newly reviewed group",await m.confirm())
        }
        do {
            let f=Fixture();f.processes=[desktop];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh();m.selected=[]
            f.processes.append(code)
            try check("new Code process is shown even though default unchecked",!(await m.confirm()) && m.processes.contains(code) && m.selected.isEmpty)
            try check("explicit desktop opt-out survives refreshed snapshot",await m.confirm())
            try check("explicit opt-outs send no signals",f.exits.isEmpty && f.processes==[desktop,code])
        }
        do {
            let f=Fixture();f.processes=[desktop];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            f.processes=[];try check("already exited target requires no signal",(await m.confirm()) && f.exits.isEmpty)
        }
        for changed in [process(301,version:2),process(301,path:"/fixture/changed/Claude")] {
            let f=Fixture();f.processes=[desktop];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            f.processes=[changed];try check("PID reuse or executable change requires review",!(await m.confirm()) && f.exits.isEmpty && m.processes==[changed])
        }
        do {
            let f=Fixture();f.processes=[desktop];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            f.unknown=[desktop.id];try check("unknown target identity prevents all network actions",!(await m.confirm()) && f.exits.isEmpty)
        }
        do {
            let f=Fixture();f.processes=[desktop];f.exitError=true;let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            try check("signal failure keeps protection and requires refresh",!(await m.confirm()) && !m.ready && f.processes==[desktop])
        }
        do {
            let f=Fixture();f.processes=[desktop];f.stubborn=true;let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            try check("non-exiting process prevents authorization",!(await m.confirm()))
            try check("graceful exit timeout bounded without force kill",f.clock>=3 && f.clock<3.2 && f.exits==[desktop.id] && f.processes==[desktop])
            m.selected=[];try check("user may explicitly opt out after timeout",await m.confirm())
        }
        do {
            let f=Fixture();f.processes=[desktop];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            f.afterExit={p in f.unknown.insert(p.id)}
            try check("unverifiable exit is not reported as completed",!(await m.confirm()))
        }
        do {
            let f=Fixture();f.processes=[desktop];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            let restart=process(305)
            f.afterExit={_ in f.processes=[restart]}
            try check("auto-restart during exit blocks network action",!(await m.confirm()))
            try check("restarted process surfaced without automatic killing",f.exits==[desktop.id] && m.selected.contains(restart.id))
            f.afterExit=nil;try check("explicit confirmation after restart succeeds",await m.confirm())
        }
        do {
            let f=Fixture();f.processes=[desktop];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            f.failLists=[3];try check("post-exit scan failure still preserves protection",!(await m.confirm()) && !m.ready && f.exits==[desktop.id])
        }
        do {
            let f=Fixture();let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            f.beforeList={n in if n==3{f.processes=[cowork]}}
            try check("new process during final scan needs confirmation",!(await m.confirm()) && f.exits.isEmpty && m.processes==[cowork])
        }
        do {
            let f=Fixture();f.processes=[desktop];let m=NetworkRiskConfirmationModel(dependencies:f.dependencies);await m.refresh()
            f.suspendList=true
            let task=Task{await m.confirm()}
            while f.pauseList==nil{await Task.yield()}
            try check("double confirmation rejected while first scan pending",!(await m.confirm()) && m.busy)
            task.cancel();f.suspendList=false;f.pauseList?.resume();f.pauseList=nil
            try check("cancelled confirmation cannot authorize network action",!(await task.value) && f.exits.isEmpty && !m.ready && !m.busy)
        }
        print("\(count) network-risk confirmation checks passed; all process and network effects are synthetic")
    }
}
