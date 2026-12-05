import Foundation
import Combine
import Darwin

@MainActor final class ClaudeCoverageModel:ObservableObject {
    struct Identity:Equatable {let deviceID:String;let keyPEM:String;let origin:String;let tokenDigest:String;var mode="website-managed"}
    struct Dependencies {
        let start:()async->Void
        let identity:()throws->Identity
        let request:(Identity,String,[String:Any])async throws->Data
        let status:()async throws->GuardStatus
        let probe:(Int,Bool)async throws->ClaudeCoverageProbe.Result
        var now:()->Date={Date()}
        var sleep:(UInt64)async throws->Void={try await Task.sleep(nanoseconds:$0)}
        var automatic=true
    }
    struct Snapshot {
        let status:GuardStatus;let context:ProtectionCoverageContext;let ip:String
        func matches(_ other:Self)->Bool {
            status.generation==other.status.generation && status.mixedPort==other.status.mixedPort && ip==other.ip && context.sourceDigest==other.context.sourceDigest && context.reportID.lowercased()==other.context.reportID.lowercased() && context.deviceID.lowercased()==other.context.deviceID.lowercased()
        }
    }
    private struct Session {
        let identity:Identity;let snapshot:Snapshot
        var record:ClaudeCoverageRecord;var pending:[String:Any]?
    }
    private struct Stop {let identity:Identity;let reason:String;let deadline:Date;var retryAt=Date.distantPast;var attempts=0}
    @Published private(set) var feed:ClaudeCoverageFeed?
    @Published private(set) var busy=false
    @Published private(set) var issue=""
    @Published private(set) var tracking=Set<String>()
    @Published private(set) var unconfirmed=Set<String>()
    @Published private(set) var stopping=Set<String>()
    private let d:Dependencies
    private var sessions=[String:Session](),stops=[String:Stop]()
    private var receipts=[String:SignedEnvelope]()
    private var loop:Task<Void,Never>?
    private var epoch=UUID()
    private var displayedIdentity:Identity?
    init(dependencies:Dependencies){d=dependencies}
    var policy:ClaudeCoveragePolicy? {
        let ms=d.now().timeIntervalSince1970*1000
        guard ms.isFinite,let feed,feed.issuedAt<=ms+5000,feed.expiresAt>ms,feed.configuration?.enabled==true else{return nil}
        return feed.configuration?.policy
    }
    var accounts:[ClaudeCoverageFeed.Account] {feed?.eligibleAccounts ?? []}
    var records:[ClaudeCoverageRecord] {feed?.coverages ?? []}

    private func snapshot(_ status:GuardStatus,identity:Identity)throws->Snapshot {
        guard ClaudeAccessPolicy.permits(status,uid:getuid(),now:d.now()),let context=status.coverageContext,context.valid(deviceID:identity.deviceID),let ip=status.exitIPv4,NodeScreeningPolicy.publicIPv4(ip) else{throw ChengluError.message("完整防护、固定出口或设备信誉上下文尚未就绪。")}
        return Snapshot(status:status,context:context,ip:ip)
    }
    private func current(identity:Identity,matching:Snapshot?=nil)async throws->Snapshot {
        guard try d.identity()==identity else{throw ChengluError.message("设备绑定已改变。")}
        let value=try snapshot(await d.status(),identity:identity)
        if let matching, !matching.matches(value){throw ChengluError.message("防护代次、配置或出口已改变。")}
        return value
    }
    private func request(_ identity:Identity,_ path:String,_ body:[String:Any])async throws->ClaudeCoverageFeed {
        guard try d.identity()==identity else{throw ChengluError.message("设备绑定已改变。")}
        let raw=try await d.request(identity,"/device/coverage/"+path,body)
        guard try d.identity()==identity else{throw ChengluError.message("设备绑定已改变。")}
        let nonce=(body["nonce"] ?? body["requestId"]) as? String ?? ""
        return try ClaudeCoverageFeed.verify(JSONDecoder().decode(SignedEnvelope.self,from:raw),keyPEM:identity.keyPEM,deviceID:identity.deviceID,nonce:nonce,now:d.now(),mode:identity.mode)
    }
    private func status(_ identity:Identity)async throws->ClaudeCoverageFeed {try await request(identity,"status",["nonce":UUID().uuidString.lowercased()])}
    private func publish(_ record:ClaudeCoverageRecord,using response:ClaudeCoverageFeed) {
        // Keep a verifiable copy of the server record without inventing a longer lease.
        guard let old=feed else{return}
        feed=ClaudeCoverageFeed(schema:old.schema,mode:old.mode,topic:old.topic,deviceId:old.deviceId,nonce:old.nonce,issuedAt:old.issuedAt,expiresAt:old.expiresAt,configuration:old.configuration,coverages:[record]+(old.coverages ?? []).filter{$0.id != record.id},coverage:nil,eligibleAccounts:old.eligibleAccounts,testOnly:old.testOnly)
    }
    func refresh()async {
        guard !busy else{return};busy=true;defer{busy=false;startLoop()}
        do {
            await d.start();let identity=try d.identity()
            if displayedIdentity != nil && displayedIdentity != identity {interrupt(reason:"user-stopped");feed=nil;receipts=[:]}
            let result=try await status(identity);displayedIdentity=identity;feed=result;issue=""
            for (id,s) in sessions {
                if s.identity != identity || !result.coverages!.contains(where:{$0.id==id && $0.current(d.now())}) {queueStop(id,reason:"user-stopped")}
            }
        }catch{feed=nil;issue="无法核验保障条款与历史记录。请检查本机绑定和业务服务；不会自动登记保障。"}
    }
    private func receipt(_ sample:Snapshot,identity:Identity)async throws->NodeReputationReceipt {
        let key=sample.context.sourceDigest+":"+sample.context.reportID+":"+sample.ip
        for candidate in [sample.context.receipt,receipts[key]].compactMap({$0}) {
            if let value=try? sample.context.reputation(candidate,keyPEM:identity.keyPEM,ip:sample.ip,now:d.now()),value.expiresAt>d.now().timeIntervalSince1970*1000+30000{return value}
        }
        let raw=try await d.request(identity,"/device/screening-reputation",["ip":sample.ip,"sourceDigest":sample.context.sourceDigest,"reportId":sample.context.reportID])
        guard try d.identity()==identity else{throw ChengluError.message("设备绑定已改变。")}
        let signed=try JSONDecoder().decode(SignedEnvelope.self,from:raw),value=try sample.context.reputation(signed,keyPEM:identity.keyPEM,ip:sample.ip,now:d.now())
        receipts[key]=signed;return value
    }
    private func observation(_ sample:Snapshot)->[String:Any] {
        ["phase":"protected","generation":sample.status.generation.lowercased(),"exitIPv4":sample.ip,"sourceDigest":sample.context.sourceDigest,"observedAt":Int64(d.now().timeIntervalSince1970*1000),"conflictFree":true,"claudeReachable":true]
    }
    func enroll(account:ClaudeCoverageFeed.Account,policyID:String,accepted:Bool)async {
        guard !busy,accepted,let terms=policy,terms.id==policyID,accounts.contains(where:{$0.id==account.id}),!records.contains(where:{$0.accountId==account.accountId && $0.current(d.now())}) else{issue="请刷新并确认当前条款；已有登记请先停止或等待记录到期。";return}
        busy=true;issue="";let operation=epoch
        defer{busy=false;startLoop()}
        do {
            let identity=try d.identity();guard displayedIdentity==identity else{throw CancellationError()}
            let before=try await current(identity:identity),probe=try await d.probe(before.status.mixedPort,true)
            guard probe.ip==before.ip,probe.reachable else{throw ChengluError.message("三次固定出口与 Claude 入口探测未通过。")}
            let r=try await receipt(before,identity:identity),sample=try await current(identity:identity,matching:before)
            guard epoch==operation,!Task.isCancelled else{throw CancellationError()}
            let body:[String:Any]=["requestId":UUID().uuidString.lowercased(),"policyId":policyID,"accepted":true,"orderId":account.orderId,"accountId":account.accountId,"receiptId":r.id,"observation":observation(sample)]
            let response=try await request(identity,"enroll",body)
            guard let record=response.coverage,record.accountId==account.accountId,record.orderId==account.orderId,record.policy==terms,record.sequence==0,record.receiptId==r.id,record.current(d.now()) else{throw ChengluError.message("登记回执与确认内容不符。")}
            publish(record,using:response)
            sessions[record.id]=Session(identity:identity,snapshot:sample,record:record)
            do {_ = try await current(identity:identity,matching:sample);guard epoch==operation,!Task.isCancelled else{throw CancellationError()}}
            catch{queueStop(record.id,reason:"user-stopped");issue="登记返回时防护或绑定已改变，已停止续报；正在通知服务端。";return}
            tracking.insert(record.id)
        }catch{
            // If the server committed but its response was lost, status/history
            // remains the authority. Never retry enrollment as a new registration.
            issue="登记未确认。请恢复完整防护，确认 IPQS 服务可用后刷新记录；已提交但未返回的记录不会自动续报。"
        }
    }
    private func queueStop(_ id:String,reason:String) {
        if let s=sessions.removeValue(forKey:id){stops[id]=Stop(identity:s.identity,reason:reason,deadline:d.now().addingTimeInterval(Double(s.record.policy.leaseSeconds)+30));stopping.insert(id)}
        tracking.remove(id);unconfirmed.remove(id)
    }
    func observe(_ status:GuardStatus?,readable:Bool=true) {
        guard busy || !sessions.isEmpty else{return}
        guard readable,let status,ClaudeAccessPolicy.permits(status,uid:getuid(),now:d.now()) else{interrupt(reason:"paused");return}
        for (id,s) in sessions {
            guard let now=try? snapshot(status,identity:s.identity),now.matches(s.snapshot) else{queueStop(id,reason:"exit-changed");epoch=UUID();continue}
        }
        startLoop()
    }
    func interrupt(reason:String="user-stopped") {
        epoch=UUID()
        for id in Array(sessions.keys){queueStop(id,reason:reason)}
        if !stops.isEmpty{issue="已停止续报，正在通知服务端。已登记窗口保留，不补记离线时段。"}
        startLoop()
    }
    func stop(_ id:String)async {
        epoch=UUID()
        if sessions[id] != nil{queueStop(id,reason:"user-stopped")}
        else if let row=records.first(where:{$0.id==id}),let identity=displayedIdentity{stops[id]=Stop(identity:identity,reason:"user-stopped",deadline:d.now().addingTimeInterval(Double(row.policy.leaseSeconds)+30));stopping.insert(id)}
        await tick();startLoop()
    }
    private func flushStops()async {
        for (id,var stop) in stops {
            if d.now()>=stop.deadline{stops[id]=nil;stopping.remove(id);issue="服务端停止确认未返回，已结束限时重试。本机不会继续续报，服务端最终状态需刷新核验。";continue}
            if d.now()<stop.retryAt{continue}
            guard (try? d.identity())==stop.identity else{stops[id]=nil;stopping.remove(id);feed=nil;issue="设备绑定已变化；旧登记不再续报，将按已签发窗口到期。";continue}
            do {
                let fresh=try await status(stop.identity)
                guard let row=fresh.coverages?.first(where:{$0.id==id}),row.phase=="monitoring" else{feed=fresh;stops[id]=nil;stopping.remove(id);continue}
                let response=try await request(stop.identity,"stop",["requestId":UUID().uuidString.lowercased(),"coverageId":id,"sequence":row.sequence+1,"reason":stop.reason])
                guard let result=response.coverage,result.id==id,result.sequence==row.sequence+1,result.phase=="stopped",result.recordedUntil==row.recordedUntil else{throw CancellationError()}
                feed=fresh;publish(result,using:response);stops[id]=nil;stopping.remove(id)
            }catch{stop.attempts+=1;stop.retryAt=d.now().addingTimeInterval(min(30,pow(2,Double(min(stop.attempts,5)))));stops[id]=stop;issue="本机已停止续报，服务端确认暂未返回。仅已签发窗口保留，稍后重试。"}
        }
    }
    func tick()async {
        guard !busy else{return};busy=true;defer{busy=false}
        await flushStops()
        for (id,var session) in sessions {
            if !session.record.current(d.now()){queueStop(id,reason:"user-stopped");issue="采样记录已到期或系统时间异常，请重新核验并登记；离线时段不会补记。";continue}
            if session.pending==nil && d.now().timeIntervalSince1970*1000<session.record.lastReceivedAt+Double(session.record.policy.sampleSeconds)*1000{continue}
            do {
                let before=try await current(identity:session.identity,matching:session.snapshot)
                if session.pending==nil {
                    let probe=try await d.probe(before.status.mixedPort,false)
                    guard probe.ip==before.ip,probe.reachable else{throw CancellationError()}
                    let r=try await receipt(before,identity:session.identity),after=try await current(identity:session.identity,matching:before)
                    guard sessions[id] != nil else{continue}
                    session.pending=["requestId":UUID().uuidString.lowercased(),"coverageId":id,"sequence":session.record.sequence+1,"receiptId":r.id,"observation":observation(after)];sessions[id]=session
                }
            }catch{queueStop(id,reason:"exit-changed");issue="防护、出口或信誉复检未通过，已停止续报；不会自动补记或重新登记。";continue}
            guard sessions[id] != nil,let pending=session.pending else{continue}
            do {
                let response=try await request(session.identity,"pulse",pending)
                guard let row=response.coverage,row.id==id,row.accountId==session.record.accountId,row.orderId==session.record.orderId,row.policy==session.record.policy,row.sequence==session.record.sequence+1 else{throw CancellationError()}
                if row.phase=="monitoring",row.receiptId != pending["receiptId"] as? String{throw CancellationError()}
                publish(row,using:response)
                guard sessions[id] != nil else{continue}
                session.record=row;session.pending=nil;sessions[id]=session;unconfirmed.remove(id)
                _ = try await current(identity:session.identity,matching:session.snapshot)
                if !row.current(d.now()){queueStop(id,reason:"user-stopped");issue="服务端已停止此登记，请刷新条款并重新核验。"}
            }catch{
                if (try? await current(identity:session.identity,matching:session.snapshot))==nil{queueStop(id,reason:"exit-changed")}
                else if sessions[id] != nil{unconfirmed.insert(id)}
                issue="续报暂未确认；仅已核验的登记窗口有效。正在重试，超时不会补记。"
            }
        }
        await flushStops()
    }
    private func startLoop() {
        guard d.automatic,loop==nil,!sessions.isEmpty || !stops.isEmpty else{return}
        loop=Task{[weak self] in
            while let self,!Task.isCancelled,!self.sessions.isEmpty || !self.stops.isEmpty {
                do{try await self.d.sleep(2_000_000_000)}catch{break}
                if Task.isCancelled{break};await self.tick()
            }
            self?.loop=nil
        }
    }
}
