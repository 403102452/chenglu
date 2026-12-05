import Foundation
import CryptoKit
import Darwin

@main struct Tests {
    @MainActor static func main()async throws {
        var count=0
        func check(_ name:String,_ value:Bool){precondition(value,name);count+=1;print("PASS "+name)}
        let f=Fixture(),m=f.make();await m.refresh()
        check("signed native account eligibility without password",m.accounts.count==2 && m.policy != nil)
        await m.enroll(account:m.accounts[0],policyID:f.policyID,accepted:false)
        check("no enrollment without explicit consent",f.rows.isEmpty)
        await m.enroll(account:m.accounts[0],policyID:f.policyID,accepted:true)
        check("enrollment performs three-exit probe and starts tracking",m.tracking.count==1 && f.probes==[true])
        let first=m.records[0],initial=first.recordedUntil
        f.now.addTimeInterval(10);await m.tick();check("no renewal before configured sample interval",m.records[0].recordedUntil==initial)
        f.now.addTimeInterval(10);f.losePulse=true;await m.tick()
        check("lost pulse response never claims new window",m.records[0].recordedUntil==initial && m.unconfirmed.contains(first.id))
        let pending=f.calls.last(where:{$0.0.hasSuffix("/pulse")})!.1
        f.now.addTimeInterval(2);await m.tick()
        let retried=f.calls.last(where:{$0.0.hasSuffix("/pulse")})!.1
        check("lost response retries exact idempotency key and sequence",pending["requestId"] as? String==retried["requestId"] as? String && pending["sequence"] as? Int64==retried["sequence"] as? Int64)
        check("retry consumes signed original window once",m.records[0].recordedUntil==initial+20000 && m.unconfirmed.isEmpty && f.probes.count==2)
        await m.enroll(account:m.accounts[1],policyID:f.policyID,accepted:true)
        check("more than one eligible account can be tracked",m.tracking.count==2)
        f.conflicts=["fixture conflict"];m.observe(try f.status());check("conflict immediately removes active tracking",m.tracking.isEmpty && m.stopping.count==2)
        await m.tick();check("conflict stops both server registrations",m.stopping.isEmpty && f.rows.allSatisfy{$0["phase"] as? String=="stopped"})

        for scenario in ["initial-paused","pause-enroll","pause-pulse","drift","source-change","generation-change","binding-change","gap","wrong-reputation","tampered-envelope"] {
            let f=Fixture(),m=f.make();await m.refresh()
            if scenario=="initial-paused"{f.phase="paused"}
            if scenario=="pause-enroll"{f.pauseEnroll=true}
            if scenario=="wrong-reputation"{f.wrongReceipt=true}
            if scenario=="tampered-envelope"{f.tamper=true}
            await m.enroll(account:m.accounts[0],policyID:f.policyID,accepted:true)
            if ["initial-paused","wrong-reputation","tampered-envelope"].contains(scenario){check(scenario+" cannot start sampling",m.tracking.isEmpty);continue}
            if scenario=="pause-enroll"{await m.tick();check("pause before enrollment response cannot start sampling",m.tracking.isEmpty && f.rows[0]["phase"] as? String=="stopped");continue}
            let old=m.records[0].recordedUntil
            f.now.addTimeInterval(scenario=="gap" ? 61:20)
            switch scenario {
            case "pause-pulse":f.pausePulse=true
            case "drift":f.ip="8.8.8.8"
            case "source-change":f.source=String(repeating:"b",count:64)
            case "generation-change":f.generation=UUID().uuidString
            case "binding-change":f.token="replacement"
            default:break
            }
            await m.tick();check(scenario+" never keeps tracking",m.tracking.isEmpty)
            if scenario != "pause-pulse"{check(scenario+" never extends the previous lease",(f.rows[0]["recordedUntil"] as? Double)==old)}
            else{check("stop reconciles a pulse committed during pause",f.rows[0]["phase"] as? String=="stopped" && (f.rows[0]["sequence"] as? Int64)==2)}
        }
        let clock=Fixture(),clockModel=clock.make();await clockModel.refresh();await clockModel.enroll(account:clockModel.accounts[0],policyID:clock.policyID,accepted:true)
        let clockRow=clockModel.records[0],clockLease=clockRow.recordedUntil
        clock.now.addTimeInterval(-5)
        check("five second clock tolerance retains verified records",clockModel.policy != nil && clockRow.current(clock.now))
        clock.now.addTimeInterval(-55)
        check("clock rollback invalidates cached policy and active record",clockModel.policy==nil && !clockRow.current(clock.now))
        await clockModel.tick()
        check("clock rollback stops sampling without extending server lease",clockModel.tracking.isEmpty && !clock.calls.contains(where:{$0.0.hasSuffix("/pulse")}) && (clock.rows[0]["recordedUntil"] as? Double)==clockLease)
        check("nonfinite clock cannot mark an old record current",!clockRow.current(Date(timeIntervalSince1970:Double.nan)))
        let sandbox=Fixture();sandbox.mode="local-sandbox";let sandboxModel=sandbox.make();await sandboxModel.refresh()
        check("explicit local sandbox identity accepts marked test policy",sandboxModel.policy != nil && sandboxModel.feed?.testOnly==true)
        await sandboxModel.enroll(account:sandboxModel.accounts[0],policyID:sandbox.policyID,accepted:true)
        check("native sandbox registration preserves test-only display marker",sandboxModel.tracking.count==1 && sandboxModel.feed?.testOnly==true)
        let sandboxNonce=UUID().uuidString.lowercased(),payload=try sandbox.envelope(["nonce":sandboxNonce],["configuration":["revision":1,"enabled":true,"policy":sandbox.policy],"coverages":sandbox.publicRows(),"eligibleAccounts":[]])
        let sandboxEnvelope=try JSONDecoder().decode(SignedEnvelope.self,from:payload)
        check("sandbox signed evidence cannot enter website identity",(try? ClaudeCoverageFeed.verify(sandboxEnvelope,keyPEM:sandbox.pem,deviceID:sandbox.device,nonce:sandboxNonce,now:sandbox.now))==nil)
        var unmarked=try JSONSerialization.jsonObject(with:Data(base64Encoded:sandboxEnvelope.payload)!) as! [String:Any];unmarked.removeValue(forKey:"testOnly")
        check("sandbox mode requires signed test-only marker",(try? ClaudeCoverageFeed.verify(sandbox.signed(unmarked),keyPEM:sandbox.pem,deviceID:sandbox.device,nonce:sandboxNonce,now:sandbox.now,mode:"local-sandbox"))==nil)
        sandbox.mode="website-managed";sandbox.now.addTimeInterval(20);await sandboxModel.tick()
        check("authority mode change cannot continue an existing registration",sandboxModel.tracking.isEmpty)
        let restarted=f.make();await restarted.refresh()
        check("app restart never silently accepts terms or starts sampling",restarted.tracking.isEmpty)
        let proof=try f.envelope(["nonce":UUID().uuidString.lowercased()],["configuration":["revision":1,"enabled":true,"policy":f.policy],"coverages":f.publicRows(),"eligibleAccounts":[]])
        let signed=try JSONDecoder().decode(SignedEnvelope.self,from:proof),object=try JSONSerialization.jsonObject(with:Data(base64Encoded:signed.payload)!) as! [String:Any],nonce=object["nonce"] as! String
        for (field,value) in [("mode","local-sandbox" as Any),("topic","network-status"),("deviceId",UUID().uuidString),("nonce",UUID().uuidString),("expiresAt",f.ms-1),("issuedAt",f.ms+6000)] {
            var bad=object;bad[field]=value;let altered=try f.signed(bad)
            check("signed wrong "+field+" rejected",(try? ClaudeCoverageFeed.verify(altered,keyPEM:f.pem,deviceID:f.device,nonce:nonce,now:f.now))==nil)
        }
        let altered=SignedEnvelope(payload:signed.payload,signature:Data(repeating:0,count:64).base64EncodedString(),keyId:"fixture")
        check("invalid signature rejected",(try? ClaudeCoverageFeed.verify(altered,keyPEM:f.pem,deviceID:f.device,nonce:nonce,now:f.now))==nil)
        let args=try ClaudeCoverageProbe.arguments(port:18790,url:"https://claude.ai/login",head:true)
        check("probe explicitly uses loopback proxy IPv4 and HTTPS",args.contains("http://127.0.0.1:18790") && args.contains("-4") && args.contains("=https") && args.contains("--noproxy"))
        check("probe has no redirect cookie credentials or direct fallback",!["--location","--insecure","--cookie","--user"].contains(where:args.contains))
        check("arbitrary probe target rejected",(try? ClaudeCoverageProbe.arguments(port:18790,url:"https://elsewhere.invalid",head:true))==nil)
        let b=BusinessBinding(deviceID:f.device,deviceToken:"PRIVATE-DEVICE-TOKEN",publicKeyPEM:f.pem,exitID:"managed",revision:1,managedTrusted:true)
        let context=ProtectionCoverageContext.make(reputation:nil,business:b,nodes:Data("PRIVATE-NODE-PASSWORD".utf8),generation:f.generation)!
        let encoded=String(decoding:try JSONEncoder().encode(context),as:UTF8.self)
        check("root read-only metadata exposes no credentials",!encoded.contains("PRIVATE") && !encoded.contains("deviceToken") && context.receipt==nil)
        let timed=Fixture();var sleeps=0
        let automatic=timed.make(automatic:true,sleep:{_ in sleeps+=1;if sleeps==1{timed.now.addTimeInterval(20)}else{throw CancellationError()}})
        await automatic.refresh();await automatic.enroll(account:automatic.accounts[0],policyID:timed.policyID,accepted:true)
        for _ in 0..<100 {if automatic.records.first?.sequence==1{break};try await Task.sleep(nanoseconds:5_000_000)}
        check("application-owned timer renews without a view or manual tick",automatic.records.first?.sequence==1 && automatic.tracking.count==1)
        automatic.interrupt();await automatic.tick()
        check("timer session stops with explicit interruption",automatic.tracking.isEmpty)
        let offline=Fixture(),offlineModel=offline.make();await offlineModel.refresh();await offlineModel.enroll(account:offlineModel.accounts[0],policyID:offline.policyID,accepted:true)
        offline.failStatus=true;offlineModel.interrupt();await offlineModel.tick();let attempts=offline.calls.count
        await offlineModel.tick();check("failed stop notification is backed off",offline.calls.count==attempts && offlineModel.stopping.count==1)
        offline.now.addTimeInterval(91);await offlineModel.tick();check("stop retries end after all possible short windows expire",offlineModel.stopping.isEmpty && offlineModel.tracking.isEmpty)
        print("\(count) native coverage checks passed; no real guard, Keychain, mailbox, payment or network changes")
    }
}
