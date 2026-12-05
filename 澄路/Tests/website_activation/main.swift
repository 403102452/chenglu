import Foundation
import CryptoKit

if CommandLine.arguments.count==3,CommandLine.arguments[1]=="--native-idle" {
    let folder=URL(fileURLWithPath:CommandLine.arguments[2])
    let intent=try JSONDecoder().decode(WebsiteActivationIntent.self,from:Data(contentsOf:folder.appendingPathComponent("input.json")))
    Task { @MainActor in
        do{_ = try await WebsiteActivationHTTP.activate(intent,allowLoopback:true);print("verified")}
        catch{print("rejected")}
        exit(0)
    }
    dispatchMain()
}
if CommandLine.arguments.count==2 {
    let folder=URL(fileURLWithPath:CommandLine.arguments[1])
    let request=try JSONDecoder().decode(WebsiteActivationRequest.self,from:Data(contentsOf:folder.appendingPathComponent("input.json")))
    try PrivateFiles.write(request.intent.body(),to:folder.appendingPathComponent("body.json"))
    try PrivateFiles.write(Data(request.curlConfiguration(body:folder.appendingPathComponent("body.json"),output:folder.appendingPathComponent("response.json")).utf8),to:folder.appendingPathComponent("request.curl"))
    if FileManager.default.fileExists(atPath:folder.appendingPathComponent("response.json").path) {
        do{_ = try request.credentials(Data(contentsOf:folder.appendingPathComponent("response.json")));print("verified")}
        catch{print("rejected")}
    }
    exit(0)
}
var count=0
func check(_ name:String,_ ok:Bool){precondition(ok,name);count+=1;print("PASS "+name)}
func rejects(_ name:String,_ body:()throws->Void){do{try body();fatalError(name)}catch{count+=1;print("PASS "+name)}}
let key=Curve25519.Signing.PrivateKey(),now=Date(),device=UUID().uuidString,token=String(repeating:"t",count:43)
let pem="-----BEGIN PUBLIC KEY-----\n"+(Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00])+key.publicKey.rawRepresentation).base64EncodedString()+"\n-----END PUBLIC KEY-----"
let intent=WebsiteActivationIntent(origin:"https://authority.invalid",publicKeyPEM:pem,code:"CL-"+String(repeating:"A",count:48),installation:"mac-"+String(repeating:"a",count:64),requestKey:UUID().uuidString)
let stamp=now.timeIntervalSince1970*1000
func value(change:[String:Any]=[:],forge:Bool=false,deliveredToken:String=token)throws->Data {
    var raw:[String:Any]=["schema":1,"mode":"website-managed","topic":"device-activation","deviceId":device,"licenseId":UUID().uuidString,"tokenHash":WebsiteActivationIntent.digest(token),"installation":intent.installation,"requestKey":intent.requestKey.lowercased(),"codeHash":intent.codeDigest,"issuedAt":stamp,"expiresAt":stamp+300000]
    raw.merge(change){_,new in new};let data=try JSONSerialization.data(withJSONObject:raw)
    let signature=forge ? Data(repeating:0,count:64) : try key.signature(for:data)
    return try JSONEncoder().encode(WebsiteActivationCredentials(deviceId:device,deviceToken:deliveredToken,receipt:SignedEnvelope(payload:data.base64EncodedString(),signature:signature.base64EncodedString(),keyId:"fixture")))
}
let credentials=try intent.verify(value(),now:now)
check("signed activation binds delivered credential",credentials.deviceId==device && credentials.deviceToken==token)
for (field,bad) in [("installation","mac-"+String(repeating:"b",count:64)),("requestKey",UUID().uuidString),("deviceId",UUID().uuidString),("codeHash",String(repeating:"b",count:64)),("mode","local-sandbox"),("topic","device-config"),("licenseId","invalid")] {
    rejects("activation rejects wrong "+field){_ = try intent.verify(value(change:[field:bad]),now:now)}
}
rejects("activation rejects forged signature"){_ = try intent.verify(value(forge:true),now:now)}
rejects("activation rejects replaced token"){_ = try intent.verify(value(deliveredToken:String(repeating:"x",count:43)),now:now)}
rejects("activation rejects expiry"){_ = try intent.verify(value(change:["expiresAt":stamp]),now:now)}
rejects("activation rejects future issue"){_ = try intent.verify(value(change:["issuedAt":stamp+6000]),now:now)}
rejects("activation rejects excessive lifetime"){_ = try intent.verify(value(change:["expiresAt":stamp+300001]),now:now)}
rejects("activation rejects oversize response"){_ = try intent.verify(Data(repeating:0,count:16385),now:now)}
let transport=WebsiteActivationRequest(intent:intent,address:"8.8.8.8",interface:"en0")
let cfg=try transport.curlConfiguration(body:URL(fileURLWithPath:"/tmp/body.json"),output:URL(fileURLWithPath:"/tmp/output.json"))
check("activation uses only fixed POST with private body file",cfg.contains("request = \"POST\"") && cfg.contains("/api/client/activate") && cfg.contains("data-binary = \"@/tmp/body.json\"") && !cfg.contains(intent.code) && !cfg.contains("Authorization"))
check("activation retains pinned interface and TLS; no redirects",cfg.contains("interface = \"if!en0\"") && cfg.contains("resolve = \"authority.invalid:443:8.8.8.8\"") && !cfg.contains("insecure") && !cfg.contains("location"))
let body=try JSONSerialization.jsonObject(with:intent.body()) as! [String:Any]
check("activation body contains only code machine and retry identity",Set(body.keys)==["code","installation","requestKey"])
for origin in ["https://claude.ai","https://api.anthropic.com","http://authority.invalid","https://authority.invalid:8443","https://authority.invalid/other"] {
    rejects("activation authority disallowed: "+origin){try WebsiteActivationIntent(origin:origin,publicKeyPEM:pem,code:intent.code,installation:intent.installation,requestKey:intent.requestKey).validate()}
}
let local=WebsiteActivationIntent(origin:"http://127.0.0.1:4178",publicKeyPEM:pem,code:intent.code,installation:intent.installation,requestKey:intent.requestKey)
rejects("root activation rejects local test origin"){try local.validate()}
try local.validate(allowLoopback:true);check("explicit nonprivileged loopback fixture validation",try local.verify(value(),now:now,allowLoopback:true).deviceId==device)
for phase in ["protected","paused","wifi-login","starting","recovering"] {var s=GuardStatus();s.installed=true;s.owner=501;s.phase=phase;check("binding forbidden in "+phase,!DeviceBindingPolicy.permits(s,uid:501))}
for phase in ["preactivation","blocked"] {var s=GuardStatus();s.installed=true;s.owner=501;s.phase=phase;check("binding allowed while "+phase,DeviceBindingPolicy.permits(s,uid:501));check("binding denied for other user while "+phase,!DeviceBindingPolicy.permits(s,uid:502))}
check("idle binding supported without root installation",DeviceBindingPolicy.permits(GuardStatus(),uid:501))
let retry=WebsiteActivationRetry(codeHash:intent.codeDigest,installation:intent.installation,origin:intent.origin,keyHash:WebsiteActivationIntent.digest(pem),requestKey:intent.requestKey,createdAt:now)
check("same activation preserves idempotency after lost reply",retry.matches(code:intent.code,installation:intent.installation,origin:intent.origin,key:pem,now:now.addingTimeInterval(299)))
check("expired retry cannot silently recycle old session",!retry.matches(code:intent.code,installation:intent.installation,origin:intent.origin,key:pem,now:now.addingTimeInterval(300)))
check("changed authority or code does not reuse retry",!retry.matches(code:intent.code,installation:intent.installation,origin:"https://other.invalid",key:pem,now:now) && !retry.matches(code:"CL-"+String(repeating:"B",count:48),installation:intent.installation,origin:intent.origin,key:pem,now:now))
let retryText=String(data:try JSONEncoder().encode(retry),encoding:.utf8)!
check("retry persistence contains no code or token",!retryText.contains(intent.code) && !retryText.contains(token))
let result=WebsiteActivationResult(owner:501,requestID:UUID(),createdAt:now,credentials:credentials)
rejects("activation result rejects wrong user"){_ = try result.read(uid:502,id:result.requestID.uuidString,now:now)}
rejects("activation result rejects stale delivery"){_ = try result.read(uid:501,id:result.requestID.uuidString,now:now.addingTimeInterval(61))}
rejects("activation result rejects wrong request"){_ = try result.read(uid:501,id:UUID().uuidString,now:now)}
let cache=try JSONEncoder().encode(SignedEnvelope(payload:JSONSerialization.data(withJSONObject:["deviceId":device]).base64EncodedString(),signature:"",keyId:""))
check("revision floor remains scoped to same device",BusinessRevisionScope.floor(deviceID:device,cachedEnvelope:cache,counter:9)==9)
check("new device does not inherit previous device revision",BusinessRevisionScope.floor(deviceID:UUID().uuidString,cachedEnvelope:cache,counter:9)==0)
print("\(count) activation policy checks passed; no real Keychain or host network changes")
