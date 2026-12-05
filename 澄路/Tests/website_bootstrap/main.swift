import Foundation
import CryptoKit

var count=0
func check(_ name:String,_ ok:Bool){precondition(ok,name);count+=1;print("PASS "+name)}
func rejects(_ name:String,_ body:()throws->Void){do{try body();fatalError(name)}catch{count+=1;print("PASS "+name)}}
if CommandLine.arguments.count==2 {
    let folder=URL(fileURLWithPath:CommandLine.arguments[1]),request=try JSONDecoder().decode(WebsiteBootstrapRequest.self,from:Data(contentsOf:folder.appendingPathComponent("request.json")))
    try PrivateFiles.write(Data(request.curlConfiguration(output:folder.appendingPathComponent("response.json")).utf8),to:folder.appendingPathComponent("request.curl"))
    if FileManager.default.fileExists(atPath:folder.appendingPathComponent("response.json").path) {
        do{_ = try request.envelope(Data(contentsOf:folder.appendingPathComponent("response.json")),minimumRevision:2);print("verified")}
        catch{print("rejected")}
    }
    exit(0)
}
let key=Curve25519.Signing.PrivateKey(),device=UUID().uuidString,license=UUID().uuidString,exitID=UUID().uuidString,now=Date()
let pem="-----BEGIN PUBLIC KEY-----\n"+(Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00])+key.publicKey.rawRepresentation).base64EncodedString()+"\n-----END PUBLIC KEY-----"
let context=ScreeningManagement(origin:"https://authority.invalid",publicKeyPEM:pem,deviceID:device,deviceToken:String(repeating:"a",count:43))
let request=WebsiteBootstrapRequest(context:context,address:"8.8.8.8",interface:"en0")
let provider:[String:Any]=["proxies":[["name":"fixture","type":"socks5","server":"1.1.1.1","port":443]]]
func response(change:[String:Any]=[:],forge:Bool=false)throws->Data {
    var raw:[String:Any]=["schema":1,"mode":"website-managed","deviceId":device,"licenseId":license,"revision":3,"issuedAt":now.timeIntervalSince1970*1000,"expiresAt":now.timeIntervalSince1970*1000+300000,"exits":[["id":exitID,"name":"Fixture","expectedIPv4":"8.8.4.4","source":"managed","testOnly":false,"provider":provider]]]
    raw.merge(change){_,new in new};let payload=try JSONSerialization.data(withJSONObject:raw),sig=forge ? Data(repeating:0,count:64) : try key.signature(for:payload)
    let envelope=SignedEnvelope(payload:payload.base64EncodedString(),signature:sig.base64EncodedString(),keyId:"fixture")
    return try JSONSerialization.data(withJSONObject:["data":JSONSerialization.jsonObject(with:JSONEncoder().encode(envelope))])
}
let envelope=try request.envelope(response(),minimumRevision:2),verified=try ManagedConfig.verify(envelope,publicKeyPEM:pem,deviceID:device,minimumRevision:2)
var binding=BusinessBinding(deviceID:device,deviceToken:context.deviceToken,publicKeyPEM:pem,exitID:exitID,revision:2)
binding.websiteOrigin=context.origin
let applied=try GuardBusiness.apply(verified,to:&binding)
check("fresh website configuration supplies authoritative nodes and expected exit",applied.1=="8.8.4.4" && binding.revision==3 && binding.managedTrusted==true && binding.licenseID==license)
rejects("signature failure cannot provide bootstrap configuration"){_ = try request.envelope(response(forge:true),minimumRevision:2)}
rejects("wrong device cannot provide bootstrap configuration"){_ = try request.envelope(response(change:["deviceId":UUID().uuidString]),minimumRevision:2)}
rejects("expired configuration cannot bootstrap"){_ = try request.envelope(response(change:["expiresAt":now.timeIntervalSince1970*1000-1]),minimumRevision:2)}
rejects("configuration rollback cannot bootstrap"){_ = try request.envelope(response(change:["revision":1]),minimumRevision:2)}
rejects("sandbox signature cannot become a website managed grant"){_ = try request.envelope(response(change:["mode":"local-sandbox"]),minimumRevision:2)}
let revoked=try ManagedConfig.verify(request.envelope(response(change:["exits":[]]),minimumRevision:2),publicKeyPEM:pem,deviceID:device,minimumRevision:2)
rejects("revoked exit never falls back to caller supplied nodes"){_ = try GuardBusiness.apply(revoked,to:&binding)}
let cfg=try request.curlConfiguration(output:URL(fileURLWithPath:"/tmp/response.json"))
check("fixed GET path with no redirect or insecure TLS",cfg.contains("/api/client/device/config") && cfg.contains("request = \"GET\"") && !cfg.contains("location") && !cfg.contains("insecure"))
check("physical interface and resolved IPv4 pinned",cfg.contains("interface = \"if!en0\"") && cfg.contains("resolve = \"authority.invalid:443:8.8.8.8\"") && cfg.contains("ipv4"))
check("proxy environment ignored and response bounded",cfg.contains("proxy = \"\"") && cfg.contains("max-time = 10") && cfg.contains("max-filesize ="))
for host in ["https://claude.ai","https://login.claude.com","https://api.anthropic.com","https://claudeusercontent.com"]{rejects("Claude origin forbidden for management: "+host){try WebsiteBootstrapRequest.validateContext(ScreeningManagement(origin:host,publicKeyPEM:pem,deviceID:device,deviceToken:context.deviceToken))}}
for address in ["127.0.0.1","192.168.1.1","160.79.104.0","160.79.111.255","34.36.57.103","34.120.108.227","35.190.46.17","::1"]{rejects("private or Claude address not granted management: "+address){try WebsiteBootstrapRequest(context:context,address:address,interface:"en0").validate()}}
for interface in ["lo0","utun123","en0\nurl=x"]{rejects("nonphysical or injected interface rejected"){try WebsiteBootstrapRequest(context:context,address:"8.8.8.8",interface:interface).validate()}}
let pf=try PFPolicy.render(endpoints:[],tunnel:nil,allowLAN:true,exceptions:[],preactivation:true,managementIPv4:["8.8.8.8"])
check("PF management access limited to root reserved group and fixed TCP 443",pf.contains("proto tcp to 8.8.8.8 port 443 user 0 group 59993") && !pf.contains("chenglu_paused_ipv4"))
check("PF Claude lock precedes management allow",pf.range(of:"chenglu_claude_lock")!.lowerBound<pf.range(of:"chenglu_management")!.lowerBound)
check("PF public IPv6 still blocked",pf.range(of:"chenglu_ipv6")!.lowerBound<pf.range(of:"chenglu_management")!.lowerBound)
rejects("management cannot coexist with active TUN"){_ = try PFPolicy.render(endpoints:[GuardEndpoint(address:"1.1.1.1",port:443,transport:"tcp")],tunnel:"utun789",allowLAN:true,exceptions:[],managementIPv4:["8.8.8.8"])}
rejects("management cannot coexist with node screening"){_ = try PFPolicy.render(endpoints:[],tunnel:nil,allowLAN:true,exceptions:[],preactivation:true,screening:[GuardEndpoint(address:"1.1.1.1",port:443,transport:"tcp")],managementIPv4:["8.8.8.8"])}
rejects("management cannot allow Claude IP via direct PF input"){_ = try PFPolicy.render(endpoints:[],tunnel:nil,allowLAN:true,exceptions:[],preactivation:true,managementIPv4:["160.79.104.1"])}
let result=WebsiteBootstrapResult(owner:501,requestID:UUID(),createdAt:now,envelope:envelope)
check("current owner can read current result",try result.read(uid:501,id:result.requestID.uuidString,now:now).payload==envelope.payload)
rejects("another owner cannot read node credentials"){_ = try result.read(uid:502,id:result.requestID.uuidString,now:now)}
rejects("wrong request cannot read node credentials"){_ = try result.read(uid:501,id:UUID().uuidString,now:now)}
rejects("stale result cannot be consumed"){_ = try result.read(uid:501,id:result.requestID.uuidString,now:now.addingTimeInterval(61))}
enum Fixture:Error{case failed}
for failure in ["none","open","fetch","signature","close"] {
    var events=[String]()
    do {
        _ = try ClosedResolution.run(open:{events.append("open");if failure=="open"{throw Fixture.failed}},resolve:{events.append("fetch");if failure=="fetch"{throw Fixture.failed};events.append("verify");return try request.envelope(response(forge:failure=="signature"),minimumRevision:2)},close:{events.append("close");if failure=="close"{throw Fixture.failed}})
        check("return only after temporary firewall exception removed",failure=="none" && events==["open","fetch","verify","close"])
    }catch{check("bootstrap failure never returns a configuration: "+failure,failure != "none" && events.last=="close")}
}
let fixture=URL(fileURLWithPath:CommandLine.arguments.count>1 ? CommandLine.arguments[1] : "test-output").appendingPathComponent("guard-fixture")
try PrivateFiles.write(Data(pf.utf8),to:fixture.appendingPathComponent("management.pf"))
print("\(count) website bootstrap policy checks passed; no host network mutations")
