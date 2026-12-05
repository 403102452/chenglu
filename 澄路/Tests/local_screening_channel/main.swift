import Foundation
import CryptoKit

@main struct LocalChannelTests {
 @MainActor static func main()async throws {
    if CommandLine.arguments.count==3,CommandLine.arguments[1]=="--exchange" {
        let folder=URL(fileURLWithPath:CommandLine.arguments[2]),raw=try JSONSerialization.jsonObject(with:Data(contentsOf:folder.appendingPathComponent("exchange.json"))) as! [String:Any]
        let context=try JSONDecoder().decode(ScreeningManagement.self,from:JSONSerialization.data(withJSONObject:raw["context"]!)),report=try JSONDecoder().decode(NodeScreeningReport.self,from:JSONSerialization.data(withJSONObject:raw["report"]!))
        let fixture=raw["origin"] as! String
        guard let origin=URLComponents(string:fixture),origin.scheme=="http",origin.host=="127.0.0.1",origin.port != nil else{fatalError("fixture must be loopback")}
        let config=URLSessionConfiguration.ephemeral;config.connectionProxyDictionary=["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0]
        let session=URLSession(configuration:config);defer{session.invalidateAndCancel()}
        let result=try await LocalScreeningChannel.exchange(context:context,ip:"8.8.8.8",report:report,port:12345,credential:"scan:11111111-1111-1111-1111-111111111111"){action,body in
            var request=URLRequest(url:URL(string:fixture+"/api/device/screening-channel/"+action)!);request.httpMethod="POST";request.httpBody=body;request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            let (data,response)=try await session.data(for:request)
            guard (response as? HTTPURLResponse)?.statusCode==200,let object=try JSONSerialization.jsonObject(with:data) as? [String:Any],let value=object["data"] else{throw ChengluError.message("fixture rejected")}
            return try JSONDecoder().decode(SignedEnvelope.self,from:JSONSerialization.data(withJSONObject:value))
        }
        let receipt=try NodeReputationReceipt.verify(result,keyPEM:context.publicKeyPEM,deviceID:context.deviceID,report:report,ip:"8.8.8.8")
        guard receipt.evidenceMode=="fixture",!receipt.eligibleForConnection else{fatalError("fixture must never admit connection")}
        print("fixture exchange verified, connection not admitted");return
    }
    if CommandLine.arguments.count==2 {
        let folder=URL(fileURLWithPath:CommandLine.arguments[1]),context=try JSONSerialization.jsonObject(with:Data(contentsOf:folder.appendingPathComponent("context.json"))) as! [String:Any]
        let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:Data(contentsOf:folder.appendingPathComponent("challenge.json")))
        do {
            let challenge=try LocalScreeningChannel.Challenge.verify(envelope,keyPEM:context["publicKeyPEM"] as! String,nonce:context["nonce"] as! String)
            let box=try challenge.seal(Data(contentsOf:folder.appendingPathComponent("payload.json")))
            try PrivateFiles.write(box,to:folder.appendingPathComponent("sealed.json"));print("sealed")
        }catch{print("rejected")}
        return
    }
    let signing=Curve25519.Signing.PrivateKey(),peer=Curve25519.KeyAgreement.PrivateKey(),nonce=UUID().uuidString,now=Date()
    let pem="-----BEGIN PUBLIC KEY-----\n"+(Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00])+signing.publicKey.rawRepresentation).base64EncodedString()+"\n-----END PUBLIC KEY-----"
    var raw:[String:Any]=["schema":1,"topic":"screening-channel","mode":"local-sandbox","id":UUID().uuidString,"nonce":nonce,"issuedAt":now.timeIntervalSince1970*1000,"expiresAt":now.timeIntervalSince1970*1000+30000,"publicKey":peer.publicKey.rawRepresentation.base64EncodedString()]
    func signed(_ object:[String:Any])throws->SignedEnvelope {let bytes=try JSONSerialization.data(withJSONObject:object);return SignedEnvelope(payload:bytes.base64EncodedString(),signature:try signing.signature(for:bytes).base64EncodedString(),keyId:"fixture")}
    var count=0
    func check(_ name:String,_ ok:Bool){precondition(ok,name);count+=1;print("PASS "+name)}
    func rejects(_ name:String,_ fn:()throws->Void){do{try fn();fatalError(name)}catch{count+=1;print("PASS "+name)}}
    let good=try signed(raw),challenge=try LocalScreeningChannel.Challenge.verify(good,keyPEM:pem,nonce:nonce,now:now)
    let body=Data("private device token and probe credential".utf8),sealed=try challenge.seal(body)
    let object=try JSONSerialization.jsonObject(with:sealed) as! [String:String]
    let shared=try peer.sharedSecretFromKeyAgreement(with:Curve25519.KeyAgreement.PublicKey(rawRepresentation:Data(base64Encoded:object["publicKey"]!)!))
    let key=shared.hkdfDerivedSymmetricKey(using:SHA256.self,salt:Data(challenge.id.utf8),sharedInfo:Data("chenglu-screening-channel-v1".utf8),outputByteCount:32)
    let opened=try AES.GCM.open(AES.GCM.SealedBox(combined:Data(base64Encoded:object["box"]!)!),using:key,authenticating:Data(challenge.id.utf8))
    check("signed challenge encrypts credentials for gateway only",opened==body && !String(decoding:sealed,as:UTF8.self).contains("private device"))
    rejects("challenge from another request rejected"){_ = try LocalScreeningChannel.Challenge.verify(good,keyPEM:pem,nonce:UUID().uuidString,now:now)}
    rejects("expired challenge rejected"){_ = try LocalScreeningChannel.Challenge.verify(good,keyPEM:pem,nonce:nonce,now:now.addingTimeInterval(31))}
    rejects("forged gateway signature rejected"){_ = try LocalScreeningChannel.Challenge.verify(SignedEnvelope(payload:good.payload,signature:Data(repeating:0,count:64).base64EncodedString(),keyId:"fixture"),keyPEM:pem,nonce:nonce,now:now)}
    for (field,value) in [("mode","website-managed"),("topic","other"),("id","bad"),("publicKey","bad")]{var invalid=raw;invalid[field]=value;rejects("reject challenge "+field){_ = try LocalScreeningChannel.Challenge.verify(signed(invalid),keyPEM:pem,nonce:nonce,now:now)}}
    raw["expiresAt"]=now.timeIntervalSince1970*1000+30001
    rejects("reject overlong challenge lifetime"){_ = try LocalScreeningChannel.Challenge.verify(signed(raw),keyPEM:pem,nonce:nonce,now:now)}
    rejects("oversized secret payload rejected"){_ = try challenge.seal(Data(repeating:1,count:4097))}
    let local=ScreeningManagement(origin:LocalScreeningChannel.origin,publicKeyPEM:pem,deviceID:UUID().uuidString,deviceToken:String(repeating:"a",count:43),localSandbox:true)
    try local.validate();check("local channel explicitly pins gateway origin",local.localSandbox==true)
    rejects("sandbox flag cannot target external origin"){try ScreeningManagement(origin:"http://attacker.example",publicKeyPEM:pem,deviceID:local.deviceID,deviceToken:local.deviceToken,localSandbox:true).validate()}
    rejects("local gateway cannot use generic proxy curl config"){_ = try local.curlConfiguration(port:12345,credential:"scan:11111111-1111-1111-1111-111111111111",payload:URL(fileURLWithPath:"/tmp/x"))}
    print("\(count) local screening channel checks passed")
 }
}
