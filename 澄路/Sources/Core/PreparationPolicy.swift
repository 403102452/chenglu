import Foundation
import CryptoKit

struct PreparationBusiness:Codable {
    struct License:Codable {let id:String;let expiresAt:Double?}
    let schema:Int;let topic:String;let mode:String;let deviceId:String;let nonce:String
    let issuedAt:Double;let expiresAt:Double;let license:License
    let accountRequired:Bool;let accountAssigned:Bool;let availableExits:Int
    static func verify(_ envelope:SignedEnvelope,keyPEM:String,deviceID:String,nonce:String,now:Date=Date())throws->Self {
        let key64=keyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard let der=Data(base64Encoded:key64),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),let payload=Data(base64Encoded:envelope.payload),payload.count<=16384,let signature=Data(base64Encoded:envelope.signature) else{throw ChengluError.message("准备状态签名封装无效。")}
        let key=try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32))
        guard key.isValidSignature(signature,for:payload) else{throw ChengluError.message("准备状态验签失败。")}
        let status=try JSONDecoder().decode(Self.self,from:payload),ms=now.timeIntervalSince1970*1000
        guard status.schema==1,status.topic=="device-preparation",["local-sandbox","website-managed"].contains(status.mode),UUID(uuidString:status.deviceId)==UUID(uuidString:deviceID),UUID(uuidString:deviceID) != nil,status.nonce==nonce,UUID(uuidString:nonce) != nil,
              status.issuedAt.isFinite,status.expiresAt.isFinite,status.issuedAt<=ms+60000,status.expiresAt>ms,status.expiresAt>status.issuedAt,status.expiresAt-status.issuedAt<=60000,
              UUID(uuidString:status.license.id) != nil,(0...5).contains(status.availableExits),status.accountRequired || !status.accountAssigned
        else{throw ChengluError.message("准备状态的设备、请求或有效期不匹配。")}
        if let expiry=status.license.expiresAt {guard expiry.isFinite,expiry>ms,expiry>=status.expiresAt,expiry<=253402300799000 else{throw ChengluError.message("准备状态中的授权已失效。")}}
        return status
    }
    func valid(deviceID:String?,now:Date)->Bool {deviceID==deviceId && issuedAt<=now.timeIntervalSince1970*1000+60000 && expiresAt>now.timeIntervalSince1970*1000}
}

struct PreparationItem:Identifiable {
    enum State:String {case ready="已确认",pending="待完成",attention="需处理",unknown="未确认",notRequired="无需此项"}
    let id:String;let title:String;let state:State;let detail:String;let action:String
}
enum PreparationPolicy {
    static func connection(_ status:GuardStatus,reachable:Bool,now:Date)->PreparationItem.State {
        guard reachable else{return .unknown}
        guard status.phase=="protected" else{return ["blocked","paused"].contains(status.phase) ? .attention : .pending}
        guard status.firewallLoaded,status.ipv6Blocked,status.dnsApplied,let checked=status.checkedAt,checked<=now.addingTimeInterval(5),now.timeIntervalSince(checked)<=90,let ip=status.exitIPv4,IPv4.isAddress(ip) else{return .unknown}
        return .ready
    }
    static func report(_ reports:[DoctorReport],profileID:UUID?,generation:String,now:Date)->DoctorReport? {
        guard let profileID else{return nil}
        return reports.filter{r in
            guard r.profileID==profileID,r.guardGeneration==generation,let finished=r.completedAt,
                  finished>=r.startedAt,finished<=now.addingTimeInterval(5),now.timeIntervalSince(finished)<=900 else{return false}
            return ["常规检查","后台自动检查"].contains(r.kind) && r.items.count==DoctorCatalog.ordinary.count && Set(r.items.map(\.id))==Set(DoctorCatalog.ordinary.map{$0.0})
        }.max{($0.completedAt ?? .distantPast)<($1.completedAt ?? .distantPast)}
    }
    static func reportState(_ report:DoctorReport?)->PreparationItem.State {
        guard let report else{return .pending}
        if report.problems>0{return .attention}
        if report.unknown>0{return .unknown}
        return .ready
    }
}
