import Foundation
import CryptoKit

/// Signed ephemeral gateway identity plus one-use encrypted credentials. A rogue
/// process occupying the loopback port cannot read a device token or proxy key.
enum LocalScreeningChannel {
    static let origin="http://127.0.0.1:19443"
    struct Challenge:Codable {
        let schema:Int;let topic:String;let mode:String;let id:String;let nonce:String
        let issuedAt:Double;let expiresAt:Double;let publicKey:String
        static func verify(_ envelope:SignedEnvelope,keyPEM:String,nonce:String,now:Date=Date())throws->Self {
            let b64=keyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
            guard let der=Data(base64Encoded:b64),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),let data=Data(base64Encoded:envelope.payload),data.count<=2048,let signature=Data(base64Encoded:envelope.signature) else{throw ChengluError.message("本机信誉通道身份无效。")}
            let key=try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32))
            guard key.isValidSignature(signature,for:data) else{throw ChengluError.message("本机信誉通道身份未通过签名验证。")}
            let result=try JSONDecoder().decode(Self.self,from:data),stamp=now.timeIntervalSince1970*1000
            guard result.schema==1,result.topic=="screening-channel",result.mode=="local-sandbox",UUID(uuidString:result.id) != nil,result.nonce==nonce,result.issuedAt<=stamp+5000,result.expiresAt>stamp,result.expiresAt>result.issuedAt,result.expiresAt-result.issuedAt<=30000,let publicKey=Data(base64Encoded:result.publicKey),publicKey.count==32 else{throw ChengluError.message("本机信誉通道已过期或不属于当前请求。")}
            _ = try Curve25519.KeyAgreement.PublicKey(rawRepresentation:publicKey)
            return result
        }
        func seal(_ payload:Data)throws->Data {
            guard payload.count<=4096,let raw=Data(base64Encoded:publicKey) else{throw ChengluError.message("本机信誉请求过大。")}
            let privateKey=Curve25519.KeyAgreement.PrivateKey(),peer=try Curve25519.KeyAgreement.PublicKey(rawRepresentation:raw)
            let shared=try privateKey.sharedSecretFromKeyAgreement(with:peer)
            let key=shared.hkdfDerivedSymmetricKey(using:SHA256.self,salt:Data(id.utf8),sharedInfo:Data("chenglu-screening-channel-v1".utf8),outputByteCount:32)
            let sealed=try AES.GCM.seal(payload,using:key,authenticating:Data(id.utf8))
            guard let box=sealed.combined else{throw ChengluError.message("无法保护本机信誉请求。")}
            return try JSONSerialization.data(withJSONObject:["id":id,"publicKey":privateKey.publicKey.rawRepresentation.base64EncodedString(),"box":box.base64EncodedString()])
        }
    }
    @MainActor static func query(context:ScreeningManagement,ip:String,report:NodeScreeningReport,port:Int,credential:String,folder:URL)async throws->SignedEnvelope {
        try await exchange(context:context,ip:ip,report:report,port:port,credential:credential){action,body in
            try await request(action,body:body,folder:folder)
        }
    }
    @MainActor static func exchange(context:ScreeningManagement,ip:String,report:NodeScreeningReport,port:Int,credential:String,send:(String,Data)async throws->SignedEnvelope)async throws->SignedEnvelope {
        try context.validate()
        guard context.localSandbox==true,context.origin==origin,IPv4.isPublicAddress(ip),report.target == .claude,(1024...65535).contains(port),credential.range(of:#"^scan:[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}$"#,options:.regularExpression) != nil else{throw ChengluError.message("本机信誉探测参数无效。")}
        let nonce=UUID().uuidString
        let envelope=try await send("start",JSONSerialization.data(withJSONObject:["nonce":nonce]))
        let challenge=try Challenge.verify(envelope,keyPEM:context.publicKeyPEM,nonce:nonce)
        try Task.checkCancellation()
        let payload=try JSONSerialization.data(withJSONObject:["deviceToken":context.deviceToken,"ip":ip,"reportId":report.id.uuidString,"sourceDigest":report.sourceDigest,"proxy":["port":port,"credential":credential]])
        let result=try await send("finish",challenge.seal(payload))
        _ = try NodeReputationReceipt.verify(result,keyPEM:context.publicKeyPEM,deviceID:context.deviceID,report:report,ip:ip)
        return result
    }
    @MainActor private static func request(_ action:String,body:Data,folder:URL)async throws->SignedEnvelope {
        guard ["start","finish"].contains(action),body.count<=8192 else{throw ChengluError.message("本机信誉请求无效。")}
        let file=folder.appendingPathComponent("channel-"+UUID().uuidString+".json");defer{try? FileManager.default.removeItem(at:file)}
        try PrivateFiles.write(body,to:file)
        let response=try await CancellableCommand.run("/usr/bin/curl",["--disable","--silent","--fail","--proto","=http","--max-time","8","--connect-timeout","2","--max-filesize","8192","--proxy","","--noproxy","*","--header","Content-Type: application/json","--data-binary","@"+file.path,origin+"/api/device/screening-channel/"+action],timeout:10)
        guard response.status==0,let object=try JSONSerialization.jsonObject(with:Data(response.output.utf8)) as? [String:Any],let raw=object["data"] else{throw ChengluError.message("本机信誉通道暂不可用，未准入此出口。")}
        return try JSONDecoder().decode(SignedEnvelope.self,from:JSONSerialization.data(withJSONObject:raw))
    }
}
