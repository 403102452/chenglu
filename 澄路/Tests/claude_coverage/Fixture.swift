import Foundation
import CryptoKit
import Darwin

@MainActor final class Fixture {
    var now=Date()
    let policyCreated=Date().timeIntervalSince1970*1000-1000
    let key=Curve25519.Signing.PrivateKey(),device=UUID().uuidString.lowercased(),policyID=UUID().uuidString.lowercased(),reportID=UUID().uuidString.lowercased(),receiptID=UUID().uuidString.lowercased()
    var mode="website-managed"
    var phase="protected",conflicts=[String](),generation=UUID().uuidString,ip="1.1.1.1",token="first",source=String(repeating:"a",count:64)
    var rows=[[String:Any]](),calls=[(String,[String:Any])](),cached=[String:Data](),probes=[Bool]()
    var tamper=false,pauseEnroll=false,pausePulse=false,losePulse=false,failStatus=false,wrongReceipt=false
    weak var model:ClaudeCoverageModel?
    var ms:Double{now.timeIntervalSince1970*1000}
    var pem:String {let prefix=Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]);return "-----BEGIN PUBLIC KEY-----\n"+(prefix+key.publicKey.rawRepresentation).base64EncodedString()+"\n-----END PUBLIC KEY-----"}
    var policy:[String:Any]{["id":policyID,"createdAt":policyCreated,"sampleSeconds":20,"leaseSeconds":60,"terms":"Fixture terms, explicit consent","basis":"membership","evidenceType":"device-reported","intervalRule":"server-received-no-backfill","stopRule":"preserve-granted-window","manualReviewRequired":true]}
    func signed(_ value:[String:Any])throws->SignedEnvelope {let raw=try JSONSerialization.data(withJSONObject:value,options:.sortedKeys);return SignedEnvelope(payload:raw.base64EncodedString(),signature:try key.signature(for:raw).base64EncodedString(),keyId:"fixture")}
    func envelope(_ body:[String:Any],_ fields:[String:Any])throws->Data {
        var value:[String:Any]=["schema":1,"mode":mode,"topic":"claude-coverage","deviceId":device,"nonce":body["nonce"] ?? body["requestId"]!,"issuedAt":ms,"expiresAt":ms+60000]
        if mode=="local-sandbox"{value["testOnly"]=true}
        value.merge(fields){_,b in b};if tamper{value["nonce"]=UUID().uuidString}
        return try JSONEncoder().encode(signed(value))
    }
    func reputation()throws->SignedEnvelope {
        try signed(["schema":1,"topic":"claude-screening","id":receiptID,"deviceId":device,"reportId":reportID,"sourceDigest":source,"ip":ip,"verdict":"passed","reason":"fixture","evidenceMode":"live","provider":wrongReceipt ? "public-feeds":"ipqs","policyVersion":wrongReceipt ? "public-feeds-v1":"ipqs-v1","evidenceType":wrongReceipt ? "public-feed-screening":"commercial-ip-reputation","issuedAt":ms-1000,"expiresAt":ms+3_600_000])
    }
    func status()throws->GuardStatus {
        var s=GuardStatus();s.owner=getuid();s.phase=phase;s.mode="protected";s.installed=true;s.firewallLoaded=true;s.dnsApplied=true;s.ipv6Blocked=true;s.checkedAt=now;s.networkConflictCheckedAt=now;s.networkConflicts=conflicts;s.generation=generation;s.exitIPv4=ip
        s.coverageContext=ProtectionCoverageContext(deviceID:device,sourceDigest:source,reportID:reportID,receipt:try reputation());return s
    }
    func publicRows()->[[String:Any]] {rows.map{row in var r=row;if r["phase"] as? String=="monitoring",(r["recordedUntil"] as! Double)<=ms{r["phase"]="expired"};return r}}
    func request(_ path:String,_ body:[String:Any])async throws->Data {
        calls.append((path,body))
        if path.hasSuffix("screening-reputation"){return try JSONEncoder().encode(reputation())}
        if path.hasSuffix("/status") {
            if failStatus{throw CancellationError()}
            return try envelope(body,["configuration":["revision":1,"enabled":true,"policy":policy],"coverages":publicRows(),"eligibleAccounts":[["accountId":"a1","orderId":"o1","email":"one@example.test","expiresAt":ms+3_600_000],["accountId":"a2","orderId":"o2","email":"two@example.test","expiresAt":ms+3_600_000]]])
        }
        if let id=body["requestId"] as? String,let r=cached[id]{return r}
        var row:[String:Any]
        if path.hasSuffix("/enroll") {
            row=["id":UUID().uuidString.lowercased(),"accountId":body["accountId"]!,"orderId":body["orderId"]!,"policy":policy,"phase":"monitoring","reason":"","startsAt":ms,"lastReceivedAt":ms,"recordedUntil":ms+60000,"sequence":0,"receiptId":receiptID,"evidenceType":"device-reported","manualReviewRequired":true]
            rows.append(row)
            if pauseEnroll{phase="paused";model?.observe(try status())}
        }else{
            let id=body["coverageId"] as! String,index=rows.firstIndex{$0["id"] as? String==id}!
            row=rows[index];row["sequence"]=body["sequence"];row["lastReceivedAt"]=ms
            if path.hasSuffix("/stop"){row["phase"]="stopped";row["reason"]=body["reason"]}
            else{row["recordedUntil"]=ms+60000;if pausePulse{phase="paused";model?.observe(try status())}}
            rows[index]=row
        }
        let response=try envelope(body,["coverage":row]);cached[body["requestId"] as! String]=response
        if path.hasSuffix("/pulse"),losePulse{losePulse=false;throw CancellationError()}
        return response
    }
    func make(automatic:Bool=false,sleep:((UInt64)async throws->Void)?=nil)->ClaudeCoverageModel {
        var deps=ClaudeCoverageModel.Dependencies(start:{},identity:{.init(deviceID:self.device,keyPEM:self.pem,origin:"https://fixture.invalid",tokenDigest:self.token,mode:self.mode)},request:{_,path,body in try await self.request(path,body)},status:{try self.status()},probe:{_,triple in self.probes.append(triple);return .init(ip:self.ip,reachable:true)},now:{self.now},automatic:automatic)
        if let sleep{deps.sleep=sleep}
        let m=ClaudeCoverageModel(dependencies:deps);model=m;return m
    }
}

