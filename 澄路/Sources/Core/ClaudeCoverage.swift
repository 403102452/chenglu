import Foundation
import CryptoKit

/// Read-only metadata, never the node credentials or the device bearer.
struct ProtectionCoverageContext:Codable {
    let deviceID:String;let sourceDigest:String;let reportID:String
    let receipt:SignedEnvelope?
    static func make(reputation:ReputationBinding?,business:BusinessBinding?,nodes:Data?,generation:String)->Self? {
        if let r=reputation{return Self(deviceID:r.business.deviceID,sourceDigest:r.report.sourceDigest,reportID:r.report.id.uuidString.lowercased(),receipt:r.receipt)}
        guard let b=business,b.managedTrusted==true,let nodes,UUID(uuidString:generation) != nil else{return nil}
        return Self(deviceID:b.deviceID,sourceDigest:NodeScreeningPolicy.digest(nodes),reportID:generation.lowercased(),receipt:nil)
    }
    func valid(deviceID:String)->Bool {self.deviceID.lowercased()==deviceID.lowercased() && UUID(uuidString:reportID) != nil && sourceDigest.range(of:#"^[a-f0-9]{64}$"#,options:.regularExpression) != nil}
    func reputation(_ envelope:SignedEnvelope,keyPEM:String,ip:String,now:Date)throws->NodeReputationReceipt {
        guard let reportID=UUID(uuidString:reportID) else{throw ChengluError.message("当前防护缺少信誉上下文。")}
        var report=NodeScreeningReport(profileID:reportID,sourceDigest:sourceDigest,target:.claude,measuredAt:now,results:[]);report.id=reportID
        let value=try NodeReputationReceipt.verify(envelope,keyPEM:keyPEM,deviceID:deviceID,report:report,ip:ip,now:now)
        guard value.eligibleForConnection,value.provider=="ipqs",value.policyVersion=="ipqs-v1",value.evidenceType=="commercial-ip-reputation" else{throw ChengluError.message("保障登记需要有效 IPQS 信誉回执；免费基础筛查不能替代。")}
        return value
    }
}

struct ClaudeCoveragePolicy:Codable,Equatable,Identifiable {
    let id:String;let createdAt:Double;let sampleSeconds:Int;let leaseSeconds:Int;let terms:String;let basis:String
    let evidenceType:String;let intervalRule:String;let stopRule:String;let manualReviewRequired:Bool
    func valid(at:Double)->Bool {
        UUID(uuidString:id) != nil && createdAt.isFinite && createdAt>0 && createdAt<=at && (5...300).contains(sampleSeconds) && leaseSeconds>sampleSeconds && leaseSeconds<=900 &&
        !terms.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && terms.count<=4000 && ["membership","order"].contains(basis) && evidenceType=="device-reported" && intervalRule=="server-received-no-backfill" && stopRule=="preserve-granted-window" && manualReviewRequired
    }
}
struct ClaudeCoverageRecord:Codable,Identifiable {
    let id:String;let accountId:String;let orderId:String;let policy:ClaudeCoveragePolicy
    let phase:String;let reason:String;let startsAt:Double;let lastReceivedAt:Double;let recordedUntil:Double;let sequence:Int64;let receiptId:String
    let evidenceType:String;let manualReviewRequired:Bool
    func valid(at:Double,localSandbox:Bool=false)->Bool {
        UUID(uuidString:id) != nil && ClaudeCoverageFeed.identifier(accountId) && ClaudeCoverageFeed.identifier(orderId) && policy.valid(at:at) &&
        ["monitoring","expired","stopped","needs-recheck"].contains(phase) && reason.count<=100 &&
        [startsAt,lastReceivedAt,recordedUntil].allSatisfy{$0.isFinite && $0>0} && startsAt>=policy.createdAt && lastReceivedAt>=startsAt && lastReceivedAt<=at && recordedUntil>=startsAt && recordedUntil<=lastReceivedAt+Double(policy.leaseSeconds)*1000 &&
        (0...9_007_199_254_740_991).contains(sequence) && (UUID(uuidString:receiptId) != nil || (localSandbox && receiptId.range(of:#"^[a-fA-F0-9-]{36}:[a-fA-F0-9-]{36}:[0-9.]{7,15}$"#,options:.regularExpression) != nil)) && evidenceType=="device-reported" && manualReviewRequired
    }
    func current(_ now:Date)->Bool {
        let ms=now.timeIntervalSince1970*1000
        return ms.isFinite && phase=="monitoring" && lastReceivedAt<=ms+5000 && recordedUntil>ms
    }
}
struct ClaudeCoverageFeed:Codable {
    struct Configuration:Codable {let revision:Int;let enabled:Bool;let policy:ClaudeCoveragePolicy?}
    struct Account:Codable,Identifiable {let accountId:String;let orderId:String;let email:String;let expiresAt:Double;var id:String{orderId+":"+accountId}}
    let schema:Int;let mode:String;let topic:String;let deviceId:String;let nonce:String;let issuedAt:Double;let expiresAt:Double
    let configuration:Configuration?;let coverages:[ClaudeCoverageRecord]?;let coverage:ClaudeCoverageRecord?;let eligibleAccounts:[Account]?
    var testOnly:Bool?=nil
    static func identifier(_ s:String)->Bool {s.range(of:#"^[A-Za-z0-9_-]{1,100}$"#,options:.regularExpression) != nil}
    static func verify(_ envelope:SignedEnvelope,keyPEM:String,deviceID:String,nonce:String,now:Date,mode:String="website-managed")throws->Self {
        let b64=keyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard let der=Data(base64Encoded:b64),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),let data=Data(base64Encoded:envelope.payload),data.count<=1_048_576,let sig=Data(base64Encoded:envelope.signature),try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32)).isValidSignature(sig,for:data) else{throw ChengluError.message("保障回执签名无效。")}
        let f=try JSONDecoder().decode(Self.self,from:data),ms=now.timeIntervalSince1970*1000
        guard ["website-managed","local-sandbox"].contains(mode),f.schema==1,f.mode==mode,(mode=="local-sandbox" ? f.testOnly==true:f.testOnly != true),f.topic=="claude-coverage",f.deviceId.lowercased()==deviceID.lowercased(),UUID(uuidString:f.nonce)==UUID(uuidString:nonce),UUID(uuidString:nonce) != nil,
              f.issuedAt.isFinite,f.expiresAt.isFinite,f.issuedAt>0,f.issuedAt<=ms+5000,f.expiresAt>ms,f.expiresAt>f.issuedAt,f.expiresAt-f.issuedAt<=60000,
              (f.coverages ?? []).count<=50,(f.eligibleAccounts ?? []).count<=100 else{throw ChengluError.message("保障回执已过期或设备、请求不符。")}
        if let c=f.configuration {
            guard f.coverage==nil,f.coverages != nil,f.eligibleAccounts != nil,c.revision>=0,c.enabled ? c.policy?.valid(at:f.issuedAt)==true : c.policy==nil else{throw ChengluError.message("保障条款响应无效。")}
        }else{guard f.coverage != nil,f.coverages==nil,f.eligibleAccounts==nil else{throw ChengluError.message("保障登记响应无效。")}}
        let records=(f.coverages ?? [])+(f.coverage.map{[$0]} ?? [])
        guard records.allSatisfy({$0.valid(at:f.issuedAt,localSandbox:mode=="local-sandbox")}),Set(records.map(\.id)).count==records.count,
              (f.eligibleAccounts ?? []).allSatisfy({identifier($0.accountId) && identifier($0.orderId) && $0.email.count<=254 && $0.email.contains("@") && !$0.email.contains(where:{$0.isNewline}) && $0.expiresAt.isFinite && $0.expiresAt>f.issuedAt}) else{throw ChengluError.message("保障记录字段无效。")}
        return f
    }
}

/// All probe requests have a fixed HTTPS target and an explicit loopback proxy.
/// No cookies, credentials, redirects or direct fallback are available here.
enum ClaudeCoverageProbe {
    struct Result {let ip:String;let reachable:Bool}
    static func arguments(port:Int,url:String,head:Bool)throws->[String] {
        guard (1024...65535).contains(port),["https://1.1.1.1/cdn-cgi/trace","https://claude.ai/login"].contains(url) else{throw ChengluError.message("保障探测参数无效。")}
        return ["--disable","-4","--silent","--proto","=https","--connect-timeout","3","--max-time","6","--max-filesize","4096","--noproxy","","--proxy","http://127.0.0.1:\(port)"]+(head ? ["--head","--suppress-connect-headers","--write-out","\nCOVERAGE_STATUS:%{http_code}"]:["--fail"])+[url]
    }
    static func run(port:Int,triple:Bool=false)async throws->Result {
        var addresses=[String]()
        for _ in 0..<(triple ? 3:1) {
            let r=try await CancellableCommand.run("/usr/bin/curl",arguments(port:port,url:"https://1.1.1.1/cdn-cgi/trace",head:false),timeout:8)
            guard r.status==0,let ip=r.output.components(separatedBy:.newlines).first(where:{$0.hasPrefix("ip=")}).map({String($0.dropFirst(3))}),NodeScreeningPolicy.publicIPv4(ip) else{throw ChengluError.message("代理出口探测未完成，未续报保障。")};addresses.append(ip)
        }
        guard Set(addresses).count==1 else{throw ChengluError.message("探测发现出口漂移，未续报保障。")}
        let r=try await CancellableCommand.run("/usr/bin/curl",arguments(port:port,url:"https://claude.ai/login",head:true),timeout:8)
        let code=r.output.components(separatedBy:.newlines).last(where:{$0.hasPrefix("COVERAGE_STATUS:")}).flatMap{Int($0.dropFirst(16))}
        return Result(ip:addresses[0],reachable:r.status==0 && code.map{(200...299).contains($0)}==true && !r.output.lowercased().contains("cf-mitigated: challenge"))
    }
}
