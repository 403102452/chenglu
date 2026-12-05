import Foundation
import CryptoKit

struct HelpCatalog:Codable {
    struct Item:Codable,Identifiable {let id:String;let title:String;let body:String;let version:Int}
    let schema:Int;let topic:String;let mode:String;let instanceId:String;let revision:Int;let nonce:String
    let issuedAt:Double;let expiresAt:Double;let items:[Item]
    static func verify(_ envelope:SignedEnvelope,keyPEM:String,instanceID:String,nonce:String?=nil,minimumRevision:Int=0,now:Date=Date())throws->Self {
        let b64=keyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard let der=Data(base64Encoded:b64),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),let payload=Data(base64Encoded:envelope.payload),payload.count<=600000,let sig=Data(base64Encoded:envelope.signature) else{throw ChengluError.message("帮助内容签名格式不正确。")}
        let key=try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32))
        guard key.isValidSignature(sig,for:payload) else{throw ChengluError.message("帮助内容签名校验失败，已保留原缓存。")}
        let c=try JSONDecoder().decode(Self.self,from:payload)
        guard c.schema==1,c.topic=="published-help",c.mode=="local-sandbox",c.instanceId==instanceID,UUID(uuidString:instanceID) != nil,c.revision>=max(1,minimumRevision),UUID(uuidString:c.nonce) != nil,c.issuedAt.isFinite,c.expiresAt.isFinite,c.issuedAt>0,c.expiresAt>c.issuedAt,c.expiresAt-c.issuedAt<=60000,c.items.count<=100,Set(c.items.map(\.id)).count==c.items.count else{throw ChengluError.message("帮助内容的来源、版本或范围不正确。")}
        if let nonce {let ms=now.timeIntervalSince1970*1000;guard c.nonce==nonce,c.issuedAt<=ms+60000,c.expiresAt>ms else{throw ChengluError.message("帮助同步响应已失效，请重新同步。")}}
        for item in c.items {guard UUID(uuidString:item.id) != nil,!item.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,item.title.utf8.count<=600,!item.body.isEmpty,item.body.utf8.count<=80000,item.version>0 else{throw ChengluError.message("帮助文章内容不完整。")}}
        return c
    }
    func search(_ query:String)->[Item] {
        let terms=query.split(whereSeparator:{$0.isWhitespace}).map(String.init)
        return items.filter{item in terms.allSatisfy{(item.title+"\n"+item.body).localizedStandardContains($0)}}
    }
}

struct HelpCache:Codable {
    let envelope:SignedEnvelope
    let savedAt:Date
    static func load(_ url:URL,keyPEM:String,instanceID:String)throws->(HelpCache,HelpCatalog)? {
        guard FileManager.default.fileExists(atPath:url.path) else{return nil}
        let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile==true,values.isSymbolicLink != true,(values.fileSize ?? Int.max)<=850000 else{throw ChengluError.message("离线帮助缓存文件不正确。")}
        let cache=try JSONDecoder().decode(Self.self,from:Data(contentsOf:url))
        return (cache,try HelpCatalog.verify(cache.envelope,keyPEM:keyPEM,instanceID:instanceID))
    }
    func save(_ url:URL)throws {try PrivateFiles.write(JSONEncoder().encode(self),to:url)}
}
