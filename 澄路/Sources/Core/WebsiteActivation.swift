import Foundation
import CryptoKit

/// Activation carries only an activation code and this machine's identifier,
/// never website passwords or Claude credentials.
struct WebsiteActivationIntent:Codable {
    let origin:String
    let publicKeyPEM:String
    let code:String
    let installation:String
    let requestKey:String
    func validate(allowLoopback:Bool=false)throws {
        if allowLoopback {
            let u=URLComponents(string:origin)
            guard u?.scheme=="http",u?.host=="127.0.0.1",u?.user==nil,u?.password==nil,u?.query==nil,u?.fragment==nil,
                  u?.path=="" || u?.path=="/",let port=u?.port,(1024...65535).contains(port),origin.utf8.count<=2048,publicKeyPEM.utf8.count<=2000 else{throw ChengluError.message("隔离官网地址无效。")}
            try ScreeningManagement.validatePublicKey(publicKeyPEM)
        }else{try WebsiteBootstrapRequest.validateAuthority(origin:origin,key:publicKeyPEM)}
        guard code.range(of:#"^CL-[A-F0-9]{48}$"#,options:.regularExpression) != nil,
              installation.range(of:#"^mac-[a-f0-9]{64}$"#,options:.regularExpression) != nil,
              UUID(uuidString:requestKey) != nil else{throw ChengluError.message("官网激活码或本机绑定请求无效。")}
    }
    var codeDigest:String{Self.digest(code)}
    static func digest(_ value:String)->String{SHA256.hash(data:Data(value.utf8)).map{String(format:"%02x",$0)}.joined()}
    func body()throws->Data {
        try validate()
        return try JSONSerialization.data(withJSONObject:["code":code,"installation":installation,"requestKey":requestKey],options:.withoutEscapingSlashes)
    }
    func verify(_ value:Data,now:Date=Date(),allowLoopback:Bool=false)throws->WebsiteActivationCredentials {
        try validate(allowLoopback:allowLoopback)
        guard value.count<=16384 else{throw ChengluError.message("激活响应过大。")}
        let result=try JSONDecoder().decode(WebsiteActivationCredentials.self,from:value)
        let b64=publicKeyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard let der=Data(base64Encoded:b64),let raw=Data(base64Encoded:result.receipt.payload),raw.count<=8192,let sig=Data(base64Encoded:result.receipt.signature),
              try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32)).isValidSignature(sig,for:raw) else{throw ChengluError.message("激活回执未通过官网签名校验。")}
        let receipt=try JSONDecoder().decode(Receipt.self,from:raw),stamp=now.timeIntervalSince1970*1000
        guard UUID(uuidString:result.deviceId) != nil,result.deviceToken.range(of:#"^[A-Za-z0-9_-]{32,200}$"#,options:.regularExpression) != nil,
              receipt.schema==1,receipt.mode=="website-managed",receipt.topic=="device-activation",
              receipt.deviceId==result.deviceId,receipt.tokenHash==Self.digest(result.deviceToken),
              receipt.installation==installation,UUID(uuidString:receipt.requestKey)==UUID(uuidString:requestKey),receipt.codeHash==codeDigest,
              UUID(uuidString:receipt.licenseId) != nil,receipt.issuedAt.isFinite,receipt.expiresAt.isFinite,
              receipt.issuedAt<=stamp+5000,receipt.expiresAt>stamp,receipt.expiresAt>receipt.issuedAt,
              receipt.expiresAt-receipt.issuedAt<=300000 else{throw ChengluError.message("激活回执已过期或与本机、本次请求不符。")}
        return result
    }
    private struct Receipt:Decodable {
        let schema:Int;let mode:String;let topic:String;let deviceId:String;let tokenHash:String
        let installation:String;let requestKey:String;let codeHash:String;let licenseId:String
        let issuedAt:Double;let expiresAt:Double
    }
}

enum DeviceBindingPolicy {
    static func permits(_ status:GuardStatus,uid:UInt32)->Bool {
        status.phase=="idle" || (status.installed && status.owner==uid && ["preactivation","blocked"].contains(status.phase))
    }
}

enum BusinessRevisionScope {
    /// The counter belongs to the device whose configuration was cached. This
    /// cache is not an authority: every new configuration is still verified,
    /// and the root journal independently pins the connected device revision.
    static func floor(deviceID:String,cachedEnvelope:Data?,counter:Int)->Int {
        guard let cachedEnvelope,let envelope=try? JSONDecoder().decode(SignedEnvelope.self,from:cachedEnvelope),
              let payload=Data(base64Encoded:envelope.payload),let raw=try? JSONSerialization.jsonObject(with:payload) as? [String:Any],
              let cached=raw["deviceId"] as? String,UUID(uuidString:cached)==UUID(uuidString:deviceID),UUID(uuidString:deviceID) != nil else{return 0}
        return max(0,counter)
    }
}

struct WebsiteActivationCredentials:Codable {
    let deviceId:String
    let deviceToken:String
    let receipt:SignedEnvelope
}

struct WebsiteActivationRequest:Codable {
    let intent:WebsiteActivationIntent
    let address:String
    let interface:String
    func validate()throws {try intent.validate();try WebsiteBootstrapRequest.validateTransport(address:address,interface:interface)}
    func curlConfiguration(body:URL,output:URL)throws->String {
        try validate()
        func q(_ text:String)throws->String {
            guard !text.unicodeScalars.contains(where:{$0.value<32 || $0.value==127}) else{throw ChengluError.message("激活请求参数无效。")}
            return "\""+text.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"")+"\""
        }
        let host=URLComponents(string:intent.origin)!.host!
        return try ["silent","fail","ipv4","proto = \"=https\"","connect-timeout = 4","max-time = 10","max-filesize = 16384","proxy = \"\"","noproxy = \"*\"","interface = "+q("if!"+interface),"resolve = "+q(host+":443:"+address),"header = \"Content-Type: application/json\"","request = \"POST\"","url = "+q("https://"+host+"/api/client/activate"),"data-binary = "+q("@"+body.path),"output = "+q(output.path)].joined(separator:"\n")+"\n"
    }
    func credentials(_ response:Data,now:Date=Date())throws->WebsiteActivationCredentials {
        guard response.count<=16384,let object=try JSONSerialization.jsonObject(with:response) as? [String:Any],let raw=object["data"] else{throw ChengluError.message("激活响应无效。")}
        return try intent.verify(JSONSerialization.data(withJSONObject:raw),now:now)
    }
}

/// Persist retry identity before sending. Contains no code, password or token.
struct WebsiteActivationRetry:Codable {
    let codeHash:String;let installation:String;let origin:String;let keyHash:String
    let requestKey:String;let createdAt:Date
    func matches(code:String,installation:String,origin:String,key:String,now:Date=Date())->Bool {
        codeHash==WebsiteActivationIntent.digest(code) && self.installation==installation && self.origin==origin && keyHash==WebsiteActivationIntent.digest(key) && UUID(uuidString:requestKey) != nil && now>=createdAt && now.timeIntervalSince(createdAt)<300
    }
}

struct WebsiteActivationResult {
    let owner:UInt32;let requestID:UUID;let createdAt:Date;let credentials:WebsiteActivationCredentials
    func read(uid:UInt32,id:String?,now:Date=Date())throws->WebsiteActivationCredentials {
        guard uid==owner,id.flatMap(UUID.init(uuidString:))==requestID,now>=createdAt,now.timeIntervalSince(createdAt)<=60 else{throw ChengluError.message("激活结果已过期或不属于本次请求。请用同一激活码重试。")}
        return credentials
    }
}
