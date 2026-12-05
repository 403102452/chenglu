import Foundation
import CryptoKit

struct BusinessNotificationFeed:Codable {
    struct Item:Codable {let id:String;let sequence:Int;let kind:String}
    struct License:Codable {let id:String;let expiresAt:Double?;let active:Bool}
    struct Network:Codable {
        let latestSequence:Int;let nextSequence:Int;let reset:Bool;let items:[Item]
        func valid(after:Int?)->Bool {
            guard latestSequence>=0,latestSequence<=9_007_199_254_740_991,nextSequence>=0,nextSequence<=latestSequence,items.count<=100 else{return false}
            if after==nil || reset{return items.isEmpty && nextSequence==latestSequence && reset==(after != nil && after!>latestSequence)}
            var previous=after!;var ids=Set<String>()
            for item in items {guard UUID(uuidString:item.id) != nil,item.kind=="network_quota",item.sequence>previous,item.sequence<=nextSequence,ids.insert(item.id).inserted else{return false};previous=item.sequence}
            return nextSequence==previous
        }
    }
    let schema:Int;let topic:String;let mode:String;let deviceId:String;let nonce:String
    let issuedAt:Double;let expiresAt:Double;let latestSequence:Int;let nextSequence:Int;let reset:Bool
    let items:[Item];let license:License?
    let unreadCount:Int?
    let network:Network?
    static func verify(_ envelope:SignedEnvelope,keyPEM:String,deviceID:String,nonce:String,after:Int?,afterNetwork:Int?=nil,now:Date=Date())throws->Self {
        let key64=keyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard let der=Data(base64Encoded:key64),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),let payload=Data(base64Encoded:envelope.payload),payload.count<=262144,let signature=Data(base64Encoded:envelope.signature) else{throw ChengluError.message("通知签名封装无效。")}
        let key=try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32))
        guard key.isValidSignature(signature,for:payload) else{throw ChengluError.message("通知签名验证失败。")}
        let f=try JSONDecoder().decode(Self.self,from:payload),ms=now.timeIntervalSince1970*1000
        guard f.schema==1,f.topic=="device-notifications",["local-sandbox","website-managed"].contains(f.mode),f.deviceId==deviceID,UUID(uuidString:deviceID) != nil,f.nonce==nonce,UUID(uuidString:nonce) != nil,f.issuedAt.isFinite,f.expiresAt.isFinite,f.issuedAt<=ms+60000,f.expiresAt>ms,f.expiresAt>f.issuedAt,f.expiresAt-f.issuedAt<=60000,f.latestSequence>=0,f.nextSequence>=0,f.nextSequence<=f.latestSequence,f.items.count<=100 else{throw ChengluError.message("通知设备、请求或有效期不匹配。")}
        if after==nil || f.reset {
            guard f.items.isEmpty,f.nextSequence==f.latestSequence,f.reset==(after != nil && after!>f.latestSequence) else{throw ChengluError.message("通知初始游标无效。")}
        }else{
            var previous=after!;var ids=Set<String>()
            for item in f.items {guard UUID(uuidString:item.id) != nil,item.kind=="ticket_reply",item.sequence>previous,item.sequence<=f.nextSequence,ids.insert(item.id).inserted else{throw ChengluError.message("通知事件顺序无效。")};previous=item.sequence}
            guard f.nextSequence==previous else{throw ChengluError.message("通知游标与事件不一致。")}
        }
        if let l=f.license {guard UUID(uuidString:l.id) != nil,l.expiresAt==nil || l.expiresAt!.isFinite && l.expiresAt!>0 && l.expiresAt!<=253402300799000 else{throw ChengluError.message("通知授权信息无效。")}}
        if let count=f.unreadCount {guard count>=0 else{throw ChengluError.message("消息未读数无效。")}}
        if let network=f.network,!network.valid(after:afterNetwork){throw ChengluError.message("流量提醒游标或事件无效。")}
        return f
    }
}

struct NotificationIntent:Equatable {
    let id:String;let body:String;let section:String
}
enum BusinessNotificationDestination {
    static func section(_ value:String?)->String? {guard let value,["tickets","devices","network"].contains(value) else{return nil};return value}
}
enum ProtectionNoticePolicy {
    static let titles:Set<String>=["系统防护已启动","系统防护已停止","内核无响应","已切换线路","网络恢复完成","连接已建立","连接未完成","连接已断开","连接已暂停","连接内核已退出","系统代理已变化","系统防护状态已更新","防护后台报告连接就绪","防护后台报告阻断状态","防护状态暂无法确认","防护后台正在恢复","防护进入认证暂停","防护进入定时暂停","防护进入开通前阻断"]
    static func title(previous:String?,phase:String,mode:String)->String? {
        guard let previous,previous != phase+":"+mode else{return nil}
        switch phase {
        case "protected":return "防护后台报告连接就绪"
        case "blocked":return "防护后台报告阻断状态"
        case "unknown":return "防护状态暂无法确认"
        case "recovering":return "防护后台正在恢复"
        case "paused":return mode=="wifi-login" ? "防护进入认证暂停" : "防护进入定时暂停"
        case "preactivation":return "防护进入开通前阻断"
        case "idle":return "系统防护已停止"
        default:return nil
        }
    }
}
struct NotificationDeliveryState:Codable {
    var deviceID:String
    var cursor:Int?
    var networkCursor:Int?
    var expiryKeys:[String]=[]
    func valid(for id:String)->Bool {deviceID==id && (cursor==nil || cursor!>=0) && (networkCursor==nil || networkCursor!>=0) && expiryKeys.count<=64 && expiryKeys.allSatisfy{$0.count<=120}}
    func plan(_ feed:BusinessNotificationFeed,now:Date=Date())->[NotificationIntent] {
        guard deviceID==feed.deviceId else{return []}
        var result=[NotificationIntent]()
        if !feed.items.isEmpty,feed.nextSequence>(cursor ?? 0) {result.append(NotificationIntent(id:"chenglu.business.reply.\(deviceID).\(feed.nextSequence)",body:feed.items.count==1 ? "服务工单收到新回复，点击查看。" : "服务工单收到 \(feed.items.count) 条新回复，点击查看。",section:"tickets"))}
        if let network=feed.network,!network.items.isEmpty,network.nextSequence>(networkCursor ?? 0) {
            result.append(NotificationIntent(id:"chenglu.business.network.\(deviceID).\(network.nextSequence)",body:"自营线路本期用量已达套餐额度，点击查看超额策略与最新接入状态。",section:"network"))
        }
        if let l=feed.license,l.active,let end=l.expiresAt {
            let remaining=end/1000-now.timeIntervalSince1970
            let stage=remaining<=0 ? "expired" : remaining<=86400 ? "day" : remaining<=3*86400 ? "soon" : ""
            let key="\(l.id).\(Int64(end)).\(stage)"
            if !stage.isEmpty && !expiryKeys.contains(key) {
                let body=stage=="expired" ? "当前测试授权已到期，请查看套餐与授权状态。" : stage=="day" ? "当前测试授权将在24小时内到期。" : "当前测试授权将在3天内到期。"
                result.append(NotificationIntent(id:"chenglu.business.expiry."+key,body:body,section:"devices"))
            }
        }
        return result
    }
    mutating func commit(_ feed:BusinessNotificationFeed,intents:[NotificationIntent]) {
        guard deviceID==feed.deviceId else{return};cursor=feed.reset ? feed.nextSequence : max(cursor ?? 0,feed.nextSequence)
        if let network=feed.network{networkCursor=network.reset ? network.nextSequence : max(networkCursor ?? 0,network.nextSequence)}
        for item in intents where item.id.hasPrefix("chenglu.business.expiry.") {let key=String(item.id.dropFirst("chenglu.business.expiry.".count));if !expiryKeys.contains(key){expiryKeys.append(key)}}
        if expiryKeys.count>64{expiryKeys.removeFirst(expiryKeys.count-64)}
    }
}
