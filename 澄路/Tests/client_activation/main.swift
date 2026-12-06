import Foundation
import CryptoKit

let key=Curve25519.Signing.PrivateKey()
let der=Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00])+key.publicKey.rawRepresentation
let pem="-----BEGIN PUBLIC KEY-----\n"+der.base64EncodedString()+"\n-----END PUBLIC KEY-----"
let now=Date(),stamp=now.timeIntervalSince1970*1000,device=UUID().uuidString.lowercased(),nonce=UUID().uuidString,license=UUID().uuidString
var count=0
func check(_ name:String,_ condition:Bool){guard condition else{fatalError(name)};count+=1;print("PASS "+name)}
func rejects(_ name:String,_ body:()throws->Void){do{try body();fatalError(name)}catch{count+=1;print("PASS "+name)}}
func signed(_ object:[String:Any])throws->SignedEnvelope {
    let bytes=try JSONSerialization.data(withJSONObject:object)
    return SignedEnvelope(payload:bytes.base64EncodedString(),signature:try key.signature(for:bytes).base64EncodedString(),keyId:"fixture")
}
let code="TEST-"+String(repeating:"A",count:40),installation="mac-"+String(repeating:"a",count:64),token=String(repeating:"t",count:48)
let receipt:[String:Any]=["schema":1,"mode":"local-sandbox","topic":"client-code-activation","deviceId":device,"tokenHash":WebsiteActivationIntent.digest(token),"codeHash":WebsiteActivationIntent.digest(code),"installation":installation,"requestKey":nonce,"licenseId":license,"issuedAt":stamp,"expiresAt":stamp+60000]
func response(_ r:[String:Any],secret:String=token)throws->Data {try JSONEncoder().encode(WebsiteActivationCredentials(deviceId:device,deviceToken:secret,receipt:signed(r)))}
check("local and official activation formats remain distinct",ClientActivationPolicy.validCode(code,website:false) && !ClientActivationPolicy.validCode(code,website:true))
let verified=try ClientActivationPolicy.verify(response(receipt),keyPEM:pem,code:code,installation:installation,requestKey:nonce,now:now)
check("valid signed activation credentials accepted",verified.deviceId==device)
rejects("modified response token rejected"){_ = try ClientActivationPolicy.verify(response(receipt,secret:String(repeating:"x",count:48)),keyPEM:pem,code:code,installation:installation,requestKey:nonce,now:now)}
rejects("activation replay for another machine rejected"){_ = try ClientActivationPolicy.verify(response(receipt),keyPEM:pem,code:code,installation:installation+"x",requestKey:nonce,now:now)}
rejects("expired activation receipt rejected"){_ = try ClientActivationPolicy.verify(response(receipt),keyPEM:pem,code:code,installation:installation,requestKey:nonce,now:now.addingTimeInterval(61))}
let prep:[String:Any]=["schema":1,"mode":"local-sandbox","topic":"device-preparation","deviceId":device,"nonce":nonce,"issuedAt":stamp,"expiresAt":stamp+60000,"license":["id":license,"expiresAt":NSNull()],"accountRequired":false,"accountAssigned":false,"availableExits":0]
let permit=SubscriptionPermit(envelope:try signed(prep),keyPEM:pem,deviceID:device.uppercased(),nonce:nonce)
check("UUID letter case does not break a valid signed entitlement",try permit.verified(now:now).license.id==license)
rejects("another device cannot borrow the entitlement"){_ = try SubscriptionPermit(envelope:signed(prep),keyPEM:pem,deviceID:UUID().uuidString,nonce:nonce).verified(now:now)}
rejects("expired permit rejected"){_ = try permit.verified(now:now.addingTimeInterval(61))}
var canonicalPrep=prep;canonicalPrep["nonce"]=nonce.lowercased();canonicalPrep["installation"]=installation
let restored=try PreparationBusiness.verify(signed(canonicalPrep),keyPEM:pem,deviceID:device.uppercased(),nonce:nonce.uppercased(),now:now)
check("canonicalized UUID challenge restores saved binding",restored.license.id==license)
try restored.requireMachine(installation)
check("signed hardware binding accepts original machine",true)
check("cached readiness accepts normalized device UUID",restored.valid(deviceID:device.uppercased(),now:now))
rejects("copied saved credential cannot restore on another machine"){try restored.requireMachine("mac-"+String(repeating:"b",count:64))}
rejects("legacy unsigned hardware claim does not skip binding check"){try permit.verified(now:now).requireMachine(installation)}
rejects("UUID normalization does not accept another challenge"){_ = try PreparationBusiness.verify(signed(canonicalPrep),keyPEM:pem,deviceID:device,nonce:UUID().uuidString,now:now)}
rejects("UUID normalization does not accept invalid challenges"){
    var invalid=canonicalPrep;invalid["nonce"]="invalid"
    _ = try PreparationBusiness.verify(signed(invalid),keyPEM:pem,deviceID:device,nonce:"invalid",now:now)
}
let nodes:[[String:Any]]=["A","B"].map{["name":$0,"type":"ss","server":"1.1.1.1","port":443,"cipher":"aes-128-gcm","password":"fixture-only"]}
let config=try JSONSerialization.jsonObject(with:FixedProxyConfig.make(nodes:nodes,selected:"节点 / B",port:18790,controller:19090,secret:String(repeating:"s",count:32))) as! [String:Any]
let groups=config["proxy-groups"] as! [[String:Any]]
check("fixed selection is configured before engine startup",(groups[0]["proxies"] as! [String]).first=="节点 / B")
check("no automatic or direct fallback group exists",groups.count==1 && groups[0]["type"] as? String=="select" && groups[0]["empty-fallback"] as? String=="REJECT" && config["rules"] as? [String]==["MATCH,"+ConfigFactory.choice])
check("coexistence config never enables TUN DNS LAN or saved selection",(config["tun"] as! [String:Bool])["enable"]==false && (config["dns"] as! [String:Bool])["enable"]==false && config["allow-lan"] as? Bool==false && (config["profile"] as! [String:Bool])["store-selected"]==false)
rejects("missing fixed line does not fall back to another"){_ = try FixedProxyConfig.make(nodes:nodes,selected:"节点 / C",port:18790,controller:19090,secret:String(repeating:"s",count:32))}
rejects("automatic mode cannot enter coexistence config"){_ = try FixedProxyConfig.make(nodes:nodes,selected:ConfigFactory.automatic,port:18790,controller:19090,secret:String(repeating:"s",count:32))}
let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
rejects("missing activation has specific guidance instead of a file-permission error"){_ = try ScreeningBinding.deviceID(at:folder)}
print("\(count) activation and coexistence checks passed")
