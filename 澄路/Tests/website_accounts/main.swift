import Foundation
import Darwin

@main struct Tests {
    @MainActor static func main()async throws {
        var count=0
        func check(_ name:String,_ value:Bool){precondition(value,name);count+=1;print("PASS "+name)}
        func protected()->GuardStatus {
            var status=GuardStatus();status.owner=getuid();status.phase="protected";status.mode="protected"
            status.firewallLoaded=true;status.dnsApplied=true;status.ipv6Blocked=true;status.networkConflicts=[]
            status.checkedAt=Date();status.networkConflictCheckedAt=Date();status.generation=UUID().uuidString
            return status
        }
        let accountID=UUID().uuidString
        func account(state:String="assigned",invite:Bool=true,expiry:Double=Date().addingTimeInterval(3600).timeIntervalSince1970*1000)->[String:Any] {
            ["id":accountID,"label":"fixture","email":"owned@example.test","tier":"test","state":state,"expiresAt":expiry,"hasInvite":invite,"loginMode":"magic_link"]
        }
        for scenario in ["website-login","website-invite","local-simulated","initial-paused","pause-after-ready","conflict-after-ready","generation-changed","cancel-during-poll","bad-link","expired","revoked","missing","no-invite"] {
            var status=protected(),opened=[URL](),copied=[String](),calls=[(String,[String:Any]?)](),startCount=0
            var model:WebsiteAccountsModel!
            if scenario=="initial-paused"{status.phase="paused"}
            var row=account()
            if scenario=="expired"{row=account(expiry:Date().addingTimeInterval(-1).timeIntervalSince1970*1000)}
            if scenario=="revoked"{row=account(state:"revoked")}
            if scenario=="no-invite"{row=account(invite:false)}
            model=WebsiteAccountsModel(dependencies:.init(start:{startCount+=1},request:{path,body in
                calls.append((path,body))
                switch path {
                case "/device/ai-accounts":return ["accounts":[row]]
                case "/device/ai-accounts/login/start":return ["requestId":"fixture","email":"owned@example.test","loginURL":"https://claude.ai/login","expiresAt":Date().addingTimeInterval(120).timeIntervalSince1970*1000]
                case "/device/ai-accounts/login/poll":
                    if scenario=="pause-after-ready"{status.phase="paused"}
                    if scenario=="conflict-after-ready"{status.networkConflicts=["fixture VPN"]}
                    if scenario=="generation-changed"{status.generation=UUID().uuidString}
                    if scenario=="cancel-during-poll"{model.login.cancel();try? await Task.sleep(nanoseconds:5_000_000)}
                    if scenario=="local-simulated"{return ["state":"simulated"]}
                    return ["state":"ready","url":scenario=="bad-link" ? "https://claude.ai/settings" : scenario=="website-invite" ? "https://claude.ai/join/team#fixture" : "https://claude.ai/magic-link#fixture"]
                case "/device/ai-accounts/login/cancel":return ["state":"ended"]
                default:throw ChengluError.message("Unexpected route")
                }
            },status:{status},open:{opened.append($0);return true},copy:{copied.append($0)},webURLAllowed:{_ in false},sleep:{try await Task.sleep(nanoseconds:$0/100)}))
            await model.load()
            check(scenario+" loads native account cards without password or launch ticket",startCount==1 && model.accounts.count==1 && model.issue.isEmpty)
            model.launch(scenario=="missing" ? UUID().uuidString : accountID,kind:["website-invite","no-invite"].contains(scenario) ? "invite":"login")
            // A double click cannot start a second waiting session.
            if model.progress.waiting{model.launch(accountID)}
            for _ in 0..<200 {if !model.progress.waiting{break};try await Task.sleep(nanoseconds:5_000_000)}
            try await Task.sleep(nanoseconds:20_000_000)
            check(scenario+" finishes",!model.progress.waiting)
            let starts=calls.filter{$0.0.hasSuffix("/start")}
            let eligible = !["expired","revoked","missing","no-invite","initial-paused"].contains(scenario)
            check(scenario+" uses device login protocol exactly once",starts.count==(eligible ? 1:0) && !calls.contains{$0.0.hasSuffix("/launch") || $0.0.contains("account-login")})
            check(scenario+" never copies login secret",copied==(eligible ? ["owned@example.test"]:[]))
            let links=opened.filter{$0.path != "/login"}
            check(scenario+" opens a link only for protected official success",links.count==(["website-login","website-invite"].contains(scenario) ? 1:0))
            if !eligible{check(scenario+" cannot open any browser",opened.isEmpty)}
            if scenario=="website-invite"{check("invite kind reaches backend",starts.first?.1?["kind"] as? String=="invite" && links.first?.path=="/join/team")}
            if ["pause-after-ready","conflict-after-ready","generation-changed","cancel-during-poll","bad-link"].contains(scenario){check(scenario+" cancels upstream",calls.contains{$0.0.hasSuffix("/cancel")})}
        }
        let ticket=String(repeating:"a",count:43)
        func ticketResponse()->[String:Any]{["url":"https://authority.example/client-login.html#ticket="+ticket,"expiresAt":Date().addingTimeInterval(60).timeIntervalSince1970*1000]}
        var opened=[URL](),calls=[String](),failList=false,wrongOrigin=false
        let webModel=WebsiteAccountsModel(dependencies:.init(start:{},request:{path,body in
            calls.append(path)
            if path=="/device/ai-accounts" {
                if failList{throw ChengluError.message("fixture unavailable")}
                return ["accounts":[account()]]
            }
            var response=ticketResponse();if wrongOrigin{response["url"]="https://untrusted.example/client-login.html#ticket="+ticket};return response
        },status:{protected()},open:{opened.append($0);return true},copy:{_ in},webURLAllowed:{$0.host=="authority.example" && $0.path=="/client-login.html"}))
        await webModel.load();failList=true;await webModel.load()
        check("failed account reload clears stale availability",webModel.accounts.isEmpty && !webModel.issue.isEmpty)
        await webModel.web("orders")
        check("customer center uses device ticket in native browser",opened.count==1 && calls.last=="/device/web-login")
        wrongOrigin=true;await webModel.web("tickets")
        check("customer center wrong authority rejected",opened.count==1)
        let before=calls.count;await webModel.web("admin")
        check("undeclared customer-center target rejected before request",calls.count==before && opened.count==1)

        let now=Date(timeIntervalSince1970:1000),expiry=1_060_000.0
        let valid="https://authority.example/client-login.html#ticket="+ticket
        check("exact single-use ticket shape accepted",CustomerCenterURLPolicy.ticket(valid,expiresAt:expiry,now:now) != nil)
        for (name,url) in [
            ("empty token","https://authority.example/client-login.html#ticket="),
            ("short token","https://authority.example/client-login.html#ticket=fixture"),
            ("extra fragment","https://authority.example/client-login.html#ticket="+ticket+"&next=/admin"),
            ("encoded token","https://authority.example/client-login.html#ticket=%61"+String(ticket.dropFirst())),
            ("query secret","https://authority.example/client-login.html?ticket="+ticket),
            ("userinfo","https://name@authority.example/client-login.html#ticket="+ticket),
            ("wrong path","https://authority.example/admin.html#ticket="+ticket),
            ("encoded path","https://authority.example/client%2dlogin.html#ticket="+ticket),
            ("newline",valid+"\n"),("space",valid+" "),
            ("file scheme","file:///client-login.html#ticket="+ticket)
        ] {check(name+" ticket rejected",CustomerCenterURLPolicy.ticket(url,expiresAt:expiry,now:now)==nil)}
        for value in [Double.nan,Double.infinity,1_000_000,1_066_000] {
            check("invalid or expired ticket lifetime rejected",CustomerCenterURLPolicy.ticket(valid,expiresAt:value,now:now)==nil)
        }
        check("local sandbox ticket supported",CustomerCenterURLPolicy.ticket("http://127.0.0.1:19443/device-login.html#ticket="+ticket,expiresAt:expiry,now:now) != nil)

        var pending=[CheckedContinuation<[String:Any],Never>](),webCalls=0,delayedOpened=[URL]()
        let delayed=WebsiteAccountsModel(dependencies:.init(start:{},request:{_,_ in
            webCalls+=1;return await withCheckedContinuation{pending.append($0)}
        },status:{protected()},open:{delayedOpened.append($0);return true},copy:{_ in},webURLAllowed:{$0.host=="authority.example"},manualURL:{URL(string:"https://authority.example/account.html?view=orders")}))
        let first=Task{await delayed.web("orders")}
        for _ in 0..<100{if !pending.isEmpty{break};await Task.yield()}
        check("web request exposes busy state",delayed.openingWeb && pending.count==1)
        await delayed.web("tickets")
        check("double click cannot mint a second ticket",webCalls==1)
        delayed.cancelWeb()
        let second=Task{await delayed.web("tickets")}
        for _ in 0..<100{if pending.count==2{break};await Task.yield()}
        pending[0].resume(returning:ticketResponse());await first.value
        check("late cancelled response cannot open or clear newer request",delayedOpened.isEmpty && delayed.openingWeb)
        pending[1].resume(returning:ticketResponse());await second.value
        check("newer request opens exactly once",delayedOpened.count==1 && !delayed.openingWeb && delayed.issue.isEmpty)
        let third=Task{await delayed.web("renew")}
        for _ in 0..<100{if pending.count==3{break};await Task.yield()}
        delayed.openCustomerCenterManually()
        check("manual fallback uses fixed page without device ticket",delayedOpened.count==2 && delayedOpened.last?.path=="/account.html" && delayedOpened.last?.fragment==nil)
        pending[2].resume(returning:ticketResponse());await third.value
        check("manual fallback cancels late automatic handoff",delayedOpened.count==2 && !delayed.openingWeb)
        let cancelledTask=Task{await delayed.web("orders")}
        for _ in 0..<100{if pending.count==4{break};await Task.yield()}
        cancelledTask.cancel();pending[3].resume(returning:ticketResponse());await cancelledTask.value
        check("cancelled caller cannot open or leave a waiting message",delayedOpened.count==2 && !delayed.openingWeb && delayed.webMessage.isEmpty)

        for (reason,expected) in [("授权已停用或到期","到期或停用"),("设备已撤销","绑定已失效"),("账号处于退款处理中","正在退款"),("https://invalid.test/#ticket=secret","免登未完成")] {
            let model=WebsiteAccountsModel(dependencies:.init(start:{},request:{_,_ in throw ChengluError.message(reason)},status:{protected()},open:{_ in preconditionFailure("must not open")},copy:{_ in},webURLAllowed:{_ in true}))
            await model.web("renew")
            check("web failure gives actionable sanitized reason",model.issue.contains(expected) && !model.issue.contains("secret") && !model.openingWeb)
        }
        for url in ["https://authority.example/account.html?view=orders","http://127.0.0.1:18478/account.html?view=orders","http://127.0.0.1:19443"] {
            check("configured manual customer page accepted",CustomerCenterURLPolicy.manual(URL(string:url)!))
        }
        for url in ["https://authority.example/admin.html","https://name@authority.example/account.html?view=orders","https://authority.example/account.html?view=orders&next=https://evil.test","https://authority.example/account.html?view=orders#ticket=secret","http://authority.example/account.html?view=orders","file:///account.html?view=orders"] {
            check("unsafe manual customer page rejected",!CustomerCenterURLPolicy.manual(URL(string:url)!))
        }
        let refused=WebsiteAccountsModel(dependencies:.init(start:{},request:{_,_ in ticketResponse()},status:{protected()},open:{_ in false},copy:{_ in},webURLAllowed:{_ in true}))
        await refused.web("orders")
        check("browser-open failure is not reported as success",!refused.issue.isEmpty && !refused.openingWeb && refused.webMessage.isEmpty)
        refused.openCustomerCenterManually()
        check("missing manual authority never guesses a destination",!refused.issue.isEmpty && refused.webMessage.isEmpty)
        print("\(count) native account entry checks passed; no real browser, mailbox, Keychain or network changes")
    }
}
