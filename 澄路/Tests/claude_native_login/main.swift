import Foundation
import Darwin

@main struct Tests {
    @MainActor static func main()async throws {
        var count=0
        func check(_ name:String,_ value:Bool){precondition(value,name);count+=1;print("PASS "+name)}
        for raw in ["https://claude.ai/magic-link#token","https://claude.ai/join/team?invite=token"]{check("allowed official link",ClaudeLaunchPolicy.allowsMagicLink(URL(string:raw)!))}
        for raw in ["http://claude.ai/magic-link","https://claude.ai:443/magic-link","https://user@claude.ai/magic-link","https://claude.ai/magic-link-evil","https://claude.ai/login","https://claude.ai/join/../login","https://claude.ai/magic-link%0A","https://claude.ai.evil/magic-link","https://claude.ai/magic-link#"+String(repeating:"x",count:4096)] {check("invalid link rejected",!ClaudeLaunchPolicy.allowsMagicLink(URL(string:raw)!))}
        func protected()->GuardStatus{var s=GuardStatus();s.owner=getuid();s.phase="protected";s.mode="protected";s.firewallLoaded=true;s.dnsApplied=true;s.ipv6Blocked=true;s.networkConflicts=[];s.checkedAt=Date();s.networkConflictCheckedAt=Date();return s}
        for scenario in ["success","initial-paused","pause-at-delivery","conflict-at-delivery","wait-conflict","resumed-new-generation","bad-url","cancel-late","simulated"] {
            var state=protected(),opened=[URL](),copied=[String](),cancelled=false,ended=false,statusCalls=0,polls=0
            if scenario=="initial-paused"{state.phase="paused"}
            var flow:ClaudeNativeLogin!
            flow=ClaudeNativeLogin(uid:getuid(),status:{statusCalls+=1;return state},request:{path,body in
                if path.hasSuffix("cancel"){cancelled=true;return ["state":"ended"]}
                if path.hasSuffix("start"){return ["requestId":"fixture","email":"owned@example.test","loginURL":"https://claude.ai/login","expiresAt":Date().addingTimeInterval(120).timeIntervalSince1970*1000]}
                polls+=1
                if scenario=="resumed-new-generation"{state.generation=UUID().uuidString}
                if scenario=="pause-at-delivery"{state.phase="paused"}
                if scenario=="conflict-at-delivery"{state.networkConflicts=["fixture VPN"]}
                if scenario=="wait-conflict"{state.networkConflicts=["fixture VPN"];return ["state":"waiting"]}
                if scenario=="cancel-late"{flow.cancel();try? await Task.sleep(nanoseconds:5_000_000)}
                if scenario=="simulated"{return ["state":"simulated"]}
                return ["state":"ready","url":scenario=="bad-url" ? "https://claude.ai/settings" : "https://claude.ai/magic-link#fixture"]
            },open:{opened.append($0);return true},copy:{copied.append($0)},changed:{if !$0.waiting{ended=true}},sleep:{delay in try await Task.sleep(nanoseconds:delay/100)})
            flow.start(accountID:"account",kind:"login")
            for _ in 0..<200 {if ended{break};try await Task.sleep(nanoseconds:5_000_000)}
            try await Task.sleep(nanoseconds:20_000_000)
            check(scenario+" ended",ended)
            check(scenario+" link opened only after final protected check",opened.filter{$0.path=="/magic-link"}.count == (scenario=="success" ? 1 : 0))
            if scenario=="success" {check("fresh gate after ready",statusCalls>=4);check("only email copied",copied==["owned@example.test"])}
            if scenario=="initial-paused"{check("initial pause sends no login poll or browser request",polls==0 && opened.isEmpty)}
            if ["pause-at-delivery","conflict-at-delivery","wait-conflict","resumed-new-generation","bad-url","cancel-late"].contains(scenario){check(scenario+" cancels upstream",cancelled)}
        }
        print("\(count) native Claude login checks passed; no real browser, mailbox or host network changes")
    }
}
