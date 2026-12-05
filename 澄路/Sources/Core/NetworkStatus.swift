import Foundation
import CryptoKit

/// Display evidence only. This type never grants network access or changes a profile.
struct NetworkStatusFeed:Codable {
    struct Policy:Codable {
        let monthlyBytes:Int64?;let rateMbps:Int64?;let connections:Int64?
        let overage:String;let existingConnections:String;let graceSeconds:Int?
        let video:String;let downloads:String
        var valid:Bool {
            [monthlyBytes,rateMbps,connections].allSatisfy{$0 == nil || ($0!>0 && $0!<=9_007_199_254_740_991)} &&
            ["suspend","notify","unspecified"].contains(overage) && ["disconnect","grace","unspecified"].contains(existingConnections) &&
            ["unspecified","allowed","excluded"].contains(video) && ["unspecified","allowed","excluded"].contains(downloads) &&
            (existingConnections=="grace" ? graceSeconds != nil && (1...86400).contains(graceSeconds!) : graceSeconds==nil)
        }
    }
    struct Usage:Codable {let period:String;let uploadBytes:Int64;let downloadBytes:Int64}
    struct Observation:Codable {
        let state:String;let measuredAt:Double?;let httpStatus:Int?
        func valid(stage:String,issuedAt:Double)->Bool {
            if state=="unknown" {return measuredAt==nil && httpStatus==nil}
            let states=stage=="clientEntry" ? ["observed"] : stage=="entryExit" ? ["same-host","upstream-connected","upstream-connect-failed","upstream-tls-failed","upstream-denied","upstream-timeout"] : ["http-response","http-denied","http-error","dns-failed","connect-failed","tls-failed","http-failed","timeout","upstream-unavailable"]
            guard states.contains(state),let measuredAt,measuredAt.isFinite,measuredAt>0,measuredAt<=issuedAt else{return false}
            if ["http-response","http-denied","http-error"].contains(state) {
                guard let code=httpStatus,(100...599).contains(code) else{return false}
                if state=="http-response"{return (200..<400).contains(code)}
                if state=="http-denied"{return [401,403,429].contains(code)}
                return !(200..<400).contains(code) && ![401,403,429].contains(code)
            }
            return httpStatus==nil
        }
        func title(now:Date,available:Bool)->String {
            let ms=now.timeIntervalSince1970*1000
            guard available,let measuredAt,measuredAt<=ms,ms-measuredAt<90000 else{return "未知 · 尚无近期证据"}
            switch state {
            case "observed":return "近期收到本用户的代理连接；不代表当前设备在线"
            case "same-host":return "入口与出口在同一执行器；公网出口 IP 仍需另行核验"
            case "upstream-connected":return "已建立固定上游 TLS 隧道；公网出口 IP 仍需另行核验"
            case "upstream-connect-failed":return "入口无法连接固定上游；未回退直连"
            case "upstream-tls-failed":return "固定上游 TLS 校验或握手失败；未回退直连"
            case "upstream-denied":return "固定上游拒绝或未完成隧道握手；未回退直连"
            case "upstream-timeout":return "固定上游握手超时；未回退直连"
            case "upstream-unavailable":return "上游出口不可用，尚未完成 Claude 探测"
            case "http-response":return "Claude 返回 HTTP \(httpStatus ?? 0)；不代表账号登录可用"
            case "http-denied":return "Claude 返回 HTTP \(httpStatus ?? 0)，目标拒绝或限流；不等于全网断线"
            case "http-error":return "Claude 返回 HTTP \(httpStatus ?? 0)，目标返回非预期响应"
            case "dns-failed":return "执行器无法解析 Claude 的可用 IPv4 地址"
            case "connect-failed":return "执行器到 Claude 的 TCP 连接失败"
            case "tls-failed":return "执行器到 Claude 的 TLS 校验或握手失败"
            case "http-failed":return "TLS 已连接，HTTP 响应未完成"
            case "timeout":return "Claude 探测超时；具体故障环节未确定"
            default:return "未知 · 尚无近期证据"
            }
        }
    }
    struct Diagnostics:Codable {
        let clientEntry:Observation;let entryExit:Observation;let exitTarget:Observation
        func valid(issuedAt:Double)->Bool {clientEntry.valid(stage:"clientEntry",issuedAt:issuedAt) && entryExit.valid(stage:"entryExit",issuedAt:issuedAt) && exitTarget.valid(stage:"exitTarget",issuedAt:issuedAt)}
    }
    struct Item:Codable,Identifiable {
        let id:String;let name:String;let expectedIPv4:String?;let testOnly:Bool?
        let entitlement:String;let state:String;let policy:Policy?;let authority:String
        let checkedAt:Double?;let leaseExpiresAt:Double?;let usage:Usage?;let connections:Int64?;let enabled:Bool?
        let diagnostics:Diagnostics?
        func quotaMessage(now:Date,feedExpiresAt:Double)->String? {
            guard fresh(now:now,feedExpiresAt:feedExpiresAt),entitlement=="active",enabled==true,
                  let p=policy,let limit=p.monthlyBytes,let usage,usage.uploadBytes+usage.downloadBytes>=limit else{return nil}
            return p.overage=="notify" ? "本期已达额度；按套餐继续接入，额度提醒可在客户端通知中查看。" : p.overage=="suspend" ? "本期已达额度；该自营线路按套餐暂停接入。" : nil
        }
        func fresh(now:Date,feedExpiresAt:Double)->Bool {
            let ms=now.timeIntervalSince1970*1000
            guard ms<feedExpiresAt,["local-owner-unix-socket","pinned-mutual-tls"].contains(authority),let checkedAt,checkedAt<=ms+10000,ms-checkedAt<15000,usage != nil,connections != nil,enabled != nil,leaseExpiresAt != nil else{return false}
            return true
        }
        func title(now:Date,feedExpiresAt:Double)->String {
            guard fresh(now:now,feedExpiresAt:feedExpiresAt) else {
                if entitlement=="revoked" && authority=="not-connected"{return "权益已停止，服务端停用未接入"}
                if entitlement=="expired" && authority=="not-connected"{return "网络权益已到期，服务端停用未接入"}
                if authority=="not-connected"{return "服务端计量尚未接入"}
                if state=="review-required"{return "需要人工核验"}
                if state=="pending"{return "等待入口执行器"}
                if entitlement=="revoked" || state=="revoke-pending"{return "停用等待确认"}
                if entitlement=="expired"{return "网络权益已到期，停用待确认"}
                return "状态未知 · 回执未更新"
            }
            if enabled==false {
                if connections==0{return "服务端已确认停止"}
                return "已拒绝新连接 · 等待已有连接结束"
            }
            if entitlement != "active"{return entitlement=="expired" ? "网络权益已到期，停用待确认" : "权益已停止，入口停用待确认"}
            if (leaseExpiresAt ?? 0)<=now.timeIntervalSince1970*1000{return "接入租期已到期，等待确认"}
            if state=="quota-exhausted"{return "本期额度已用尽"}
            return state=="active" ? "入口接入已确认" : "入口状态待确认"
        }
    }
    let schema:Int;let topic:String;let mode:String;let deviceId:String;let licenseId:String;let nonce:String
    let issuedAt:Double;let expiresAt:Double;let items:[Item]
    static func verify(_ envelope:SignedEnvelope,keyPEM:String,deviceID:String,nonce:String,expectedMode:String,now:Date=Date())throws->Self {
        let base64=keyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard let der=Data(base64Encoded:base64),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),let data=Data(base64Encoded:envelope.payload),data.count<=262144,let signature=Data(base64Encoded:envelope.signature) else{throw ChengluError.message("网络状态签名封装无效。")}
        let key=try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32))
        guard key.isValidSignature(signature,for:data) else{throw ChengluError.message("网络状态签名无效。")}
        let f=try JSONDecoder().decode(Self.self,from:data),ms=now.timeIntervalSince1970*1000
        guard f.schema==1,f.topic=="device-network",["website-managed","local-sandbox"].contains(f.mode),f.mode==expectedMode,
              UUID(uuidString:deviceID) != nil,f.deviceId==deviceID,UUID(uuidString:f.licenseId) != nil,
              UUID(uuidString:nonce) != nil,f.nonce==nonce,f.issuedAt.isFinite,f.expiresAt.isFinite,
              f.issuedAt<=ms+5000,f.issuedAt>=ms-30000,f.expiresAt>ms,f.expiresAt>f.issuedAt,f.expiresAt-f.issuedAt<=30000,f.items.count<=50
        else{throw ChengluError.message("网络状态的设备、请求或有效期不匹配。")}
        var ids=Set<String>()
        for item in f.items {
            guard UUID(uuidString:item.id) != nil,ids.insert(item.id).inserted,!item.name.isEmpty,item.name.count<=100,
                  !item.name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
                  item.expectedIPv4==nil || IPv4.isAddress(item.expectedIPv4!),["active","expired","revoked"].contains(item.entitlement),
                  ["active","quota-exhausted","pending","revoke-pending","draining","stopped","review-required","unknown","not-connected"].contains(item.state),
                  ["local-owner-unix-socket","pinned-mutual-tls","not-connected"].contains(item.authority),item.policy==nil || item.policy!.valid
            else{throw ChengluError.message("网络条款或状态字段无效。")}
            if let diagnostics=item.diagnostics,!diagnostics.valid(issuedAt:f.issuedAt){throw ChengluError.message("分段诊断回执无效。")}
            if let checked=item.checkedAt {
                guard ["local-owner-unix-socket","pinned-mutual-tls"].contains(item.authority),checked.isFinite,checked>0,checked<=f.issuedAt+10000,
                      let lease=item.leaseExpiresAt,lease.isFinite,lease>0,lease<=checked+100000,
                      let connections=item.connections,(0...9_007_199_254_740_991).contains(connections),item.enabled != nil,
                      let usage=item.usage,usage.period.range(of:#"^\d{4}-(0[1-9]|1[0-2])$"#,options:.regularExpression) != nil,
                      (0...9_007_199_254_740_991).contains(usage.uploadBytes),(0...9_007_199_254_740_991).contains(usage.downloadBytes)
                else{throw ChengluError.message("网络计量回执无效。")}
            }else if item.usage != nil || item.connections != nil || item.enabled != nil || item.leaseExpiresAt != nil {
                throw ChengluError.message("没有检测时间的用量不能视为真实计量。")
            }
        }
        return f
    }
}
