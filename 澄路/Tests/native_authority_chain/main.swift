import Foundation
import Darwin

@MainActor final class Chain {
    let origin:URL,token:String,mode:String,account:String
    var status=GuardStatus(),opened=[URL](),copies=[String](),calls=[String]()
    var readyReceived=false
    init(_ input:[String:String])throws {
        guard let raw=input["origin"],let url=URL(string:raw),url.host=="127.0.0.1",url.scheme=="http",
              let token=input["token"],let mode=input["mode"],let account=input["account"] else{throw ChengluError.message("fixture input invalid")}
        origin=url;self.token=token;self.mode=mode;self.account=account
        status.owner=getuid();status.phase="protected";status.mode="protected";status.firewallLoaded=true
        status.dnsApplied=true;status.ipv6Blocked=true;status.networkConflicts=[];status.exitIPv4="1.1.1.1"
        status.checkedAt=Date();status.networkConflictCheckedAt=Date();status.generation=UUID().uuidString
    }
    func request(_ path:String,_ body:[String:Any]?)async throws->[String:Any] {
        calls.append(path)
        if path.hasSuffix("/poll"),["waiting-pause","cancel"].contains(mode) {
            Task{@MainActor in
                try? await Task.sleep(nanoseconds:100_000_000)
                if mode=="waiting-pause"{status.phase="paused"}else{model.login.cancel()}
            }
        }
        let raw=try await BusinessHTTP.request(origin:origin,path:path,token:token,body:body)
        guard let value=try JSONSerialization.jsonObject(with:raw) as? [String:Any] else{throw ChengluError.message("fixture response invalid")}
        if path.hasSuffix("/poll"),value["state"] as? String=="ready" {
            readyReceived=true
            if mode=="ready-pause"{status.phase="paused"}
            if mode=="ready-conflict"{status.networkConflicts=["synthetic VPN"]}
        }
        return value
    }
    lazy var model=WebsiteAccountsModel(dependencies:.init(start:{},request:{[self] in try await request($0,$1)},status:{[self] in status},open:{[self] in opened.append($0);return true},copy:{[self] in copies.append($0)},webURLAllowed:{_ in false}))
    func run()async throws->[String:Any] {
        await model.load()
        guard model.accounts.count==1,model.accounts.first?.id==account,model.accounts.first?.available==true else{throw ChengluError.message("bound account listing failed")}
        let email=model.accounts[0].email
        model.launch(account,kind:mode=="invite" ? "invite":"login")
        let deadline=Date().addingTimeInterval(12)
        while model.progress.waiting && Date()<deadline {try await Task.sleep(nanoseconds:50_000_000)}
        guard !model.progress.waiting else{model.login.cancel();throw ChengluError.message("native login did not finish")}
        // Let the HTTP cancellation reach the real server and its held mailbox read finish.
        try await Task.sleep(nanoseconds:800_000_000)
        let success=["login","invite"].contains(mode)
        guard opened.first?.absoluteString=="https://claude.ai/login",copies==[email],opened.count==(success ? 2:1) else{throw ChengluError.message("native handoff effects mismatch")}
        if success {
            guard readyReceived,let final=opened.last,ClaudeLaunchPolicy.allowsMagicLink(final),final.path.hasPrefix(mode=="invite" ? "/join":"/magic-link") else{throw ChengluError.message("official link not delivered")}
        }else {
            guard calls.contains("/device/ai-accounts/login/cancel") else{throw ChengluError.message("cancel did not reach transport")}
        }
        if ["revoked","refund"].contains(mode){await model.load();guard model.accounts.isEmpty,!model.issue.isEmpty else{throw ChengluError.message("inactive device retained account cards")}}
        return ["scenario":mode,"accountListLoaded":true,"officialPageRequested":true,"finalLinkOpened":success,"readyReceived":readyReceived,"cancelRequested":calls.contains("/device/ai-accounts/login/cancel"),"accountCardsAfter":model.accounts.count,"realBrowserOpened":false,"hostNetworkModified":false]
    }
}

@main struct NativeAuthorityChain {
    @MainActor static func main()async {
        do {
            let raw=FileHandle.standardInput.readDataToEndOfFile()
            let input=try JSONDecoder().decode([String:String].self,from:raw)
            let chain=try Chain(input)
            let result:[String:Any]
            if input["mode"]=="transport" {
                var rejected=0
                for raw in ["https://example.invalid","http://localhost:19443","http://user@127.0.0.1:19443","http://127.0.0.1:19443/remote","http://127.0.0.1:19443/?x=y"] {
                    do{_ = try await BusinessHTTP.request(origin:URL(string:raw)!,path:"/health")}catch{rejected+=1}
                }
                do{_ = try await BusinessHTTP.request(origin:chain.origin,path:"/device/config",token:chain.token);throw ChengluError.message("redirect accepted")}
                catch ChengluError.message(let reason){guard reason != "redirect accepted" else{throw ChengluError.message("redirect accepted")}}
                guard rejected==5 else{throw ChengluError.message("nonloopback origin accepted")}
                result=["scenario":"transport","invalidOriginsRejected":rejected,"redirectRejected":true]
            }else{result=try await chain.run()}
            let encoded=try JSONSerialization.data(withJSONObject:result,options:.sortedKeys)
            FileHandle.standardOutput.write(encoded)
        }catch {
            // Do not print underlying server responses, addresses or credential-bearing errors.
            fputs("Native authority chain assertion failed\n",stderr);exit(1)
        }
    }
}
