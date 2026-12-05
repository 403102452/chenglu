import Foundation
import Darwin

@main struct CoverageChain {
    @MainActor static func main()async throws {
        let input=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))) as! [String:Any]
        let origin=URL(string:input["origin"] as! String)!,device=input["deviceID"] as! String,key=input["keyPEM"] as! String,token=input["token"] as! String
        let receipt=try JSONDecoder().decode(SignedEnvelope.self,from:JSONSerialization.data(withJSONObject:input["receipt"]!))
        let generation=input["generation"] as? String ?? UUID().uuidString,report=input["reportID"] as! String,source=input["sourceDigest"] as! String
        var paused=false,losePulse=true,calls=[(String,String)](),count=0
        func check(_ name:String,_ ok:Bool){precondition(ok,name);count+=1;print("PASS "+name)}
        let identity=ClaudeCoverageModel.Identity(deviceID:device,keyPEM:key,origin:origin.absoluteString,tokenDigest:"fixture-only",mode:input["mode"] as? String ?? "website-managed")
        func status()->GuardStatus {
            var s=GuardStatus();s.owner=getuid();s.phase=paused ? "paused":"protected";s.mode="protected";s.installed=true;s.firewallLoaded=true;s.ipv6Blocked=true;s.dnsApplied=true;s.networkConflicts=[];s.checkedAt=Date();s.networkConflictCheckedAt=Date();s.exitIPv4="1.1.1.1";s.generation=generation
            s.coverageContext=ProtectionCoverageContext(deviceID:device,sourceDigest:source,reportID:report,receipt:receipt);return s
        }
        let model=ClaudeCoverageModel(dependencies:.init(start:{},identity:{identity},request:{_,path,body in
            calls.append((path,body["requestId"] as? String ?? ""))
            let data=try await BusinessHTTP.request(origin:origin,path:path,token:token,body:body)
            if path.hasSuffix("/pulse"),losePulse{losePulse=false;throw CancellationError()}
            return data
        },status:{status()},probe:{_,_ in .init(ip:"1.1.1.1",reachable:true)},automatic:false))
        await model.refresh();check("real business service signed policy accepted",model.policy != nil && model.accounts.count==1)
        await model.enroll(account:model.accounts[0],policyID:model.policy!.id,accepted:true)
        check("native enrollment committed through real gateway",model.tracking.count==1)
        let id=model.records[0].id,until=model.records[0].recordedUntil
        try await Task.sleep(nanoseconds:UInt64(input["waitNanoseconds"] as? Double ?? 5_100_000_000))
        await model.tick();check("lost real HTTP reply cannot extend displayed window",model.unconfirmed.contains(id) && model.records[0].recordedUntil==until)
        await model.tick();check("real server replay recovers exactly once",model.unconfirmed.isEmpty && model.records[0].sequence==1 && model.records[0].recordedUntil>until)
        let pulses=calls.filter{$0.0.hasSuffix("/pulse")};check("native retry sends original request UUID",pulses.count==2 && pulses[0].1==pulses[1].1)
        paused=true;model.observe(status());await model.tick()
        check("pause stops real server registration",model.tracking.isEmpty && model.stopping.isEmpty && model.records[0].phase=="stopped")
        let restart=ClaudeCoverageModel(dependencies:.init(start:{},identity:{identity},request:{_,path,body in try await BusinessHTTP.request(origin:origin,path:path,token:token,body:body)},status:{status()},probe:{_,_ in preconditionFailure("restart cannot silently probe")},automatic:false))
        await restart.refresh();check("restart reads server history without auto enrollment",restart.records.first?.phase=="stopped" && restart.tracking.isEmpty)
        print("\(count) native/gateway/Python coverage checks passed; fake guard and probes, real isolated ledger")
    }
}
