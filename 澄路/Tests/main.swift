import CryptoKit
import Foundation
import Darwin

if CommandLine.arguments.count==6,CommandLine.arguments[1]=="--preparation-verify" {
    let args=CommandLine.arguments
    let e=try JSONDecoder().decode(SignedEnvelope.self,from:Data(contentsOf:URL(fileURLWithPath:args[2])))
    _ = try PreparationBusiness.verify(e,keyPEM:String(contentsOfFile:args[3],encoding:.utf8),deviceID:args[4],nonce:args[5])
    print("Verified signed preparation status");exit(0)
}

var passed = 0
func check(_ name: String, _ condition: @autoclosure () throws -> Bool) throws {
    guard try condition() else { fatalError("FAIL: " + name) }
    passed += 1; print("PASS " + name)
}
func rejects(_ name: String, _ body: () throws -> Void) {
    do { try body(); fatalError("FAIL expected rejection: " + name) } catch { passed += 1; print("PASS " + name) }
}
func dictionary(_ data: Data) throws -> [String: Any] { try JSONSerialization.jsonObject(with:data) as! [String:Any] }

if CommandLine.arguments.count==5,CommandLine.arguments[1]=="--business-agent-fixture" {
    let folder=URL(fileURLWithPath:CommandLine.arguments[2]),port=Int(CommandLine.arguments[3])!,node=URL(fileURLWithPath:CommandLine.arguments[4])
    let plan=BusinessAgentPlan(node:node,folder:folder,userHome:FileManager.default.homeDirectoryForCurrentUser,port:port)
    let file=folder.appendingPathComponent("background-agent.plist")
    try PrivateFiles.write(PropertyListSerialization.data(fromPropertyList:plan.propertyList(),format:.xml,options:0),to:file)
    print(String(decoding:try JSONSerialization.data(withJSONObject:["label":plan.label,"plist":file.path]),as:UTF8.self));exit(0)
}

if CommandLine.arguments.count == 6 && CommandLine.arguments[1] == "--fixture" {
    let directory=URL(fileURLWithPath:CommandLine.arguments[2])
    let upstream=Int(CommandLine.arguments[3])!, mixed=Int(CommandLine.arguments[4])!, api=Int(CommandLine.arguments[5])!
    try PrivateFiles.directory(directory)
    // 完整外部配置中的控制端口、TUN、规则不应成为应用的运行配置。
    let provider="""
    external-controller: 0.0.0.0:29999
    tun:
      enable: true
    rules:
      - MATCH,DIRECT
    proxies:
      - name: loopback-test
        type: socks5
        server: 127.0.0.1
        port: \(upstream)
    """
    try PrivateFiles.write(ProfileImporter.normalize(Data(provider.utf8)),to:directory.appendingPathComponent("provider.yaml"))
    try PrivateFiles.write(ConfigFactory.make(providerFile:"provider.yaml",mixedPort:mixed,controllerPort:api,secret:"chenglu-local-integration-test-secret",allowLAN:false,healthCheck:false),to:directory.appendingPathComponent("config.json"))
    exit(0)
}

let auth=Data("aes-128-gcm:pass:word".utf8).base64EncodedString()
let ss=try ProfileImporter.parseLink("ss://\(auth)@example.com:443#Test%20SS")
try check("SS SIP002 名称与密码", ss["password"] as? String == "pass:word" && ss["name"] as? String == "Test SS")
let whole=Data("aes-128-gcm:secret@example.com:8443".utf8).base64EncodedString()
try check("旧版 SS Base64", try ProfileImporter.parseLink("ss://"+whole)["port"] as? Int == 8443)
let vless=try ProfileImporter.parseLink("vless://00000000-0000-4000-8000-000000000001@example.com:443?security=reality&pbk=public-key&sid=abcd&fp=chrome&type=tcp#Test")
try check("VLESS Reality 参数", (vless["reality-opts"] as? [String:String])?["short-id"] == "abcd")
try check("TLS 默认校验", vless["skip-cert-verify"] as? Bool == false)
let trojan=try ProfileImporter.parseLink("trojan://p%40ss@example.com:443?type=ws&path=%2Fproxy&host=cdn.example.com&sni=sni.example.com#Test")
try check("Trojan 百分号凭据", trojan["password"] as? String == "p@ss")
try check("WS 路径与 Host", (trojan["ws-opts"] as? [String:Any])?["path"] as? String == "/proxy")
try check("Hysteria2 别名", try ProfileImporter.parseLink("hy2://secret@example.com:443?sni=example.com")["type"] as? String == "hysteria2")
let vm=Data(#"{"v":"2","ps":"VM","add":"example.com","port":"443","id":"00000000-0000-4000-8000-000000000001","aid":"0","net":"ws","host":"cdn.example.com","path":"/x","tls":"tls"}"#.utf8).base64EncodedString()
try check("VMess 字符串端口", try ProfileImporter.parseLink("vmess://"+vm)["port"] as? Int == 443)
let pair="socks5://user:pass@127.0.0.1:1080#Same\nsocks5://user:pass@127.0.0.1:1081#Same"
let two=try dictionary(ProfileImporter.normalize(Data(pair.utf8)))["proxies"] as! [[String:Any]]
try check("重名节点自动区分", two[0]["name"] as? String != two[1]["name"] as? String)
let b64=Data(pair.utf8).base64EncodedString()
try check("Base64 订阅", (try dictionary(ProfileImporter.normalize(Data(b64.utf8)))["proxies"] as? [[String:Any]])?.count == 2)
rejects("拒绝空配置") { _ = try ProfileImporter.normalize(Data()) }
rejects("拒绝过大配置") { _ = try ProfileImporter.normalize(Data(repeating:65,count:ProfileImporter.maximumBytes+1)) }
rejects("拒绝缺少节点的 JSON") { _ = try ProfileImporter.normalize(Data(#"{"external-controller":"0.0.0.0:9999"}"#.utf8)) }
rejects("拒绝错误 VLESS UUID") { _ = try ProfileImporter.parseLink("vless://not-uuid@example.com:443") }
rejects("拒绝错误端口") { _ = try ProfileImporter.parseLink("trojan://secret@example.com:99999") }
rejects("不静默忽略不支持的传输") { _ = try ProfileImporter.parseLink("vless://00000000-0000-4000-8000-000000000001@example.com:443?type=xhttp") }
let sanitized=try dictionary(ProfileImporter.normalize(Data(#"{"secret":"hostile","tun":{"enable":true},"proxies":[{"name":"a","type":"socks5","server":"127.0.0.1","port":1080}]}"#.utf8)))
try check("JSON 仅保留节点", Set(sanitized.keys) == Set(["proxies"]))
let config=try dictionary(ConfigFactory.make(providerFile:"provider.yaml",mixedPort:18790,controllerPort:19090,secret:String(repeating:"a",count:32),allowLAN:true))
try check("运行 JSON 不含 YAML 不接受的斜杠转义", !String(decoding:ConfigFactory.make(providerFile:"provider.yaml",mixedPort:18790,controllerPort:19090,secret:String(repeating:"a",count:32),allowLAN:true),as:UTF8.self).contains("\\/"))
try check("控制接口仅本机", config["external-controller"] as? String == "127.0.0.1:19090")
try check("代理接口仅本机", config["allow-lan"] as? Bool == false && config["bind-address"] as? String == "127.0.0.1")
try check("不会隐式启用 TUN", (config["tun"] as? [String:Bool])?["enable"] == false)
try check("最终规则走出口选择", (config["rules"] as? [String])?.last == "MATCH,出口选择")
let groups=config["proxy-groups"] as! [[String:Any]]
try check("空组不直连回退", groups.allSatisfy { $0["empty-fallback"] as? String == "REJECT" })
rejects("拒绝端口冲突") { _ = try ConfigFactory.make(providerFile:"p",mixedPort:10000,controllerPort:10000,secret:String(repeating:"a",count:32),allowLAN:true) }
rejects("拒绝短 API 密钥") { _ = try ConfigFactory.make(providerFile:"p",mixedPort:10000,controllerPort:10001,secret:"abc",allowLAN:true) }
let original:[String:Any] = ["HTTPEnable":1,"HTTPProxy":"old.example","HTTPPort":8080,"ProxyAutoConfigEnable":1,"ProxyAutoConfigURLString":"https://private.example/pac","Unrelated":"keep"]
let applied=ProxyPlan.enabled(original:original,port:18790)
let restored=ProxyPlan.restore(original:original,applied:applied,current:applied)
try check("完整恢复原代理与 PAC", NSDictionary(dictionary:restored).isEqual(to:original))
try check("启用时保留无关字段", applied["Unrelated"] as? String == "keep")
var changed=applied;changed["HTTPProxy"]="new.example";changed["HTTPPort"]=9999
let merged=ProxyPlan.restore(original:original,applied:applied,current:changed)
try check("不覆盖后来设置的代理", merged["HTTPProxy"] as? String == "new.example" && merged["HTTPPort"] as? Int == 9999)
try check("未被后来修改的 HTTPS 恢复为原值", merged["HTTPSProxy"] == nil)
try check("识别当前代理所有权", ProxyPlan.isOwned(applied,port:18790) && !ProxyPlan.isOwned(applied,port:18791))
try check("完整代理设置验证通过", ProxyPlan.isFullyApplied(applied,port:18790))
try check("部分代理被修改不能标记完整接管", !ProxyPlan.isFullyApplied(changed,port:18790))
var otherPAC=applied;otherPAC["ProxyAutoConfigEnable"]=1;otherPAC["ProxyAutoConfigURLString"]="https://new.example/pac"
try check("PAC 被重新开启不能标记完整接管", !ProxyPlan.isFullyApplied(otherPAC,port:18790))
let restoredPAC=ProxyPlan.restore(original:original,applied:applied,current:otherPAC)
try check("保留其他软件的新 PAC", restoredPAC["ProxyAutoConfigURLString"] as? String == "https://new.example/pac")
let temp=URL(fileURLWithPath:CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory()).appendingPathComponent("chenglu-tests-"+UUID().uuidString)
try PrivateFiles.write(Data("test".utf8),to:temp.appendingPathComponent("private.json"))
let attrs=try FileManager.default.attributesOfItem(atPath:temp.appendingPathComponent("private.json").path)
try check("配置文件权限 0600", (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
try FileManager.default.removeItem(at:temp)
print("\n\(passed) core checks passed")

// System protection policy tests never install or load rules.
let nodeData=try ProfileImporter.normalize(Data("socks5://127.0.0.1:18999#loopback".utf8))
let safeNodes=try NodePolicy.sanitize(nodeData)
try check("防护模式接受标准节点",safeNodes.count==1)
rejects("防护模式拒绝文件路径字段") { _ = try NodePolicy.sanitize(Data(#"{"proxies":[{"name":"a","type":"http","server":"example.com","port":443,"certificate":"/etc/private"}]}"#.utf8)) }
rejects("防护模式拒绝IPv6上游") {_ = try NodePolicy.sanitize(Data(#"{"proxies":[{"name":"a","type":"http","server":"::1","port":443}]}"#.utf8))}
rejects("防护模式拒绝关闭证书校验") {_ = try NodePolicy.sanitize(Data(#"{"proxies":[{"name":"a","type":"http","server":"example.com","port":443,"skip-cert-verify":true}]}"#.utf8))}
let endpoint=GuardEndpoint(address:"127.0.0.1",port:18999,transport:"tcp")
let pf=try PFPolicy.render(endpoints:[endpoint],tunnel:"utun199",allowLAN:true,exceptions:[])
try check("系统层规则阻断所有非回环IPv6",pf.contains("block drop out quick on ! lo0 inet6 all"))
try check("PF代理出口仅允许内核UID和GID",pf.contains("port 18999 user 0 group 59991"))
try check("PF无内核时默认阻断IPv4",try PFPolicy.render(endpoints:[endpoint],tunnel:nil,allowLAN:false,exceptions:[]).contains("chenglu_fail_closed"))
try check("TUN放行不产生floating state",pf.contains("on utun199 inet all no state"))
try check("DNS接管优先于物理DNS阻断",pf.range(of:"chenglu_tun")!.lowerBound < pf.range(of:"chenglu_dns")!.lowerBound)
try check("物理DNS阻断优先于局域网放行",pf.range(of:"chenglu_dns")!.lowerBound < pf.range(of:"chenglu_exception")!.lowerBound)
rejects("拒绝全部IPv4直连例外") {_ = try PFPolicy.render(endpoints:[endpoint],tunnel:nil,allowLAN:false,exceptions:["0.0.0.0/0"])}
rejects("拒绝伪造TUN名称注入") {_ = try PFPolicy.render(endpoints:[endpoint],tunnel:"utun1\npass all",allowLAN:false,exceptions:[])}
rejects("缺少PF入口不能标记防护") {try PFPolicy.validateRootRules("",existingAnchors:"",ownActive:false)}
rejects("有条件PF入口不能标记防护") {try PFPolicy.validateRootRules("anchor \"com.apple/*\" in",existingAnchors:"",ownActive:false)}
rejects("未知全局quick pass拒绝接管") {try PFPolicy.validateRootRules("pass out quick all\nanchor \"com.apple/*\" all",existingAnchors:"",ownActive:false)}
try PFPolicy.validateRootRules("anchor \"com.apple/*\" all",existingAnchors:"com.apple",ownActive:false)
try check("接受精确PF父入口",true)
let pausedPF=try PFPolicy.render(endpoints:[endpoint],tunnel:"utun199",allowLAN:true,exceptions:[],paused:true)
try check("暂停直连也仅允许内核进程身份",pausedPF.contains("all user 0 group 59991 keep state (if-bound) label \"chenglu_paused_ipv4\""))
let protectedConfig=try GuardConfig.make(nodes:safeNodes,endpoints:[endpoint],options:GuardOptions(),secret:String(repeating:"s",count:48),interface:"en0")
let protectedObject=try dictionary(protectedConfig)
try check("系统模式启用TUN",(protectedObject["tun"] as? [String:Any])?["enable"] as? Bool==true)
try check("系统模式DNS只绑定回环53",(protectedObject["dns"] as? [String:Any])?["listen"] as? String=="127.0.0.1:53")
let pausedObject=try dictionary(GuardConfig.make(nodes:safeNodes,endpoints:[endpoint],options:GuardOptions(),secret:String(repeating:"s",count:48),interface:"en0",paused:true))
let pausedRules=pausedObject["rules"] as! [String]
try check("暂停保留Claude代理规则",pausedRules.contains("DOMAIN-SUFFIX,claude.ai,出口选择") && pausedRules.last=="MATCH,DIRECT")
try check("诊断出口在暂停时也走代理",pausedRules.contains("IP-CIDR,1.1.1.1/32,出口选择,no-resolve"))
let fixture=URL(fileURLWithPath:CommandLine.arguments.count>1 ? CommandLine.arguments[1] : NSTemporaryDirectory()).appendingPathComponent("guard-fixture")
try PrivateFiles.write(protectedConfig,to:fixture.appendingPathComponent("guard.json"))
try PrivateFiles.write(Data(pf.utf8),to:fixture.appendingPathComponent("rules.pf"))
print("\n\(passed) total core and policy checks passed")

// Verify payload bytes, device binding, replay floor and expiration independently
// of the Node backend's own cryptographic library.
let signingKey=Curve25519.Signing.PrivateKey()
let derPrefix=Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00])
let pem="-----BEGIN PUBLIC KEY-----\n"+(derPrefix+signingKey.publicKey.rawRepresentation).base64EncodedString()+"\n-----END PUBLIC KEY-----\n"
let deviceID=UUID().uuidString
let now=Date()
let signedBody:[String:Any]=["schema":1,"mode":"local-sandbox","deviceId":deviceID,"revision":3,"issuedAt":now.timeIntervalSince1970*1000,"expiresAt":now.addingTimeInterval(600).timeIntervalSince1970*1000,"exits":[["id":"exit-one","name":"测试出口","expectedIPv4":"","testOnly":true,"provider":["proxies":safeNodes]]]]
let signedBytes=try JSONSerialization.data(withJSONObject:signedBody,options:.withoutEscapingSlashes)
let envelope=SignedEnvelope(payload:signedBytes.base64EncodedString(),signature:try signingKey.signature(for:signedBytes).base64EncodedString(),keyId:"test")
try check("客户端验签接受正确设备的有效配置",try ManagedConfig.verify(envelope,publicKeyPEM:pem,deviceID:deviceID,minimumRevision:2,now:now).exits.count==1)
rejects("客户端验签拒绝其他设备") {_ = try ManagedConfig.verify(envelope,publicKeyPEM:pem,deviceID:UUID().uuidString,minimumRevision:2,now:now)}
rejects("客户端验签拒绝版本回退") {_ = try ManagedConfig.verify(envelope,publicKeyPEM:pem,deviceID:deviceID,minimumRevision:4,now:now)}
rejects("客户端验签拒绝过期配置") {_ = try ManagedConfig.verify(envelope,publicKeyPEM:pem,deviceID:deviceID,minimumRevision:2,now:now.addingTimeInterval(601))}
var tampered=signedBytes;tampered[10]^=1
rejects("客户端验签拒绝字节篡改") {_ = try ManagedConfig.verify(SignedEnvelope(payload:tampered.base64EncodedString(),signature:envelope.signature,keyId:"test"),publicKeyPEM:pem,deviceID:deviceID,minimumRevision:2,now:now)}
for field in ["network","ws-opts","grpc-opts","reality-opts"] {
    var bad=safeNodes[0];bad[field]=42
    rejects("严格拒绝错误类型参数"+field){_ = try NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":[bad]]))}
}
rejects("禁止组播直连例外") {_ = try PFPolicy.render(endpoints:[endpoint],tunnel:nil,allowLAN:false,exceptions:["224.0.0.0/16"])}
print("\n\(passed) total core, policy and signed configuration checks passed")
try check("网络体检29项且不含业务后台检查",DoctorCatalog.ordinary.count==29 && DoctorCatalog.ordinary.allSatisfy{!DoctorCatalog.businessIDs.contains($0.0)})
try check("独立浏览器L10不混入常规检查",!DoctorCatalog.ordinary.contains{$0.0=="L10"})
try check("缺少证据的安全项默认未检测",DoctorCatalog.initial().allSatisfy{$0.verdict == .unknown})
print("\n\(passed) checks passed including doctor evidence defaults")

let redacted=DiagnosticRedactor.redact("v4 203.0.113.9 v6 [2001:db8::1] link fe80::1%en0 mixed ::ffff:192.0.2.4 time 22:10:03 url https://example.test/?token=sensitive")
try check("诊断隐藏IPv4与IPv6地址",!redacted.contains("203.0.113.9") && !redacted.contains("2001:db8") && !redacted.contains("fe80::1") && !redacted.contains("::ffff"))
try check("诊断隐藏URL且不误删时间",!redacted.contains("sensitive") && redacted.contains("22:10:03"))
print("\(passed) checks passed including diagnostic redaction")

try check("同出口切线接受锁定IPv4",LinePolicy.acceptsExit(expected:"203.0.113.1",observed:"203.0.113.1"))
try check("同出口切线拒绝不同IPv4",!LinePolicy.acceptsExit(expected:"203.0.113.1",observed:"203.0.113.2"))
try check("首次锁定也必须获得合法IPv4",!LinePolicy.acceptsExit(expected:nil,observed:"unknown"))
let switchTime=Date(timeIntervalSince1970:1000)
try check("自动选线小幅波动不切换",!LinePolicy.improvesAutomatic(current:200,candidate:150,lastSwitch:switchTime,now:switchTime.addingTimeInterval(200)))
try check("自动选线三分钟驻留防抖",!LinePolicy.improvesAutomatic(current:300,candidate:100,lastSwitch:switchTime,now:switchTime.addingTimeInterval(179)))
try check("自动选线充分改善且驻留后可切换",LinePolicy.improvesAutomatic(current:300,candidate:100,lastSwitch:switchTime,now:switchTime.addingTimeInterval(180)))
let managedGroups=(try JSONSerialization.jsonObject(with:GuardConfig.make(nodes:safeNodes,endpoints:[endpoint],options:GuardOptions(),secret:String(repeating:"x",count:40),interface:"en0")) as! [String:Any])["proxy-groups"] as! [[String:Any]]
try check("系统防护禁止内核未经出口核验自行切线",managedGroups.allSatisfy{$0["type"] as? String=="select"})
let lanRules=try PFPolicy.render(endpoints:[endpoint],tunnel:nil,allowLAN:true,exceptions:[])
try check("局域网发现只放行IPv4 mDNS地址端口",lanRules.contains("to 224.0.0.251 port 5353") && !lanRules.contains("to 224.0.0.0/4"))
print("\(passed) checks passed including line policy")

// Pre-activation cannot become a generic root-network exception.
let waitingPF=try PFPolicy.render(endpoints:[],tunnel:nil,allowLAN:true,exceptions:[],preactivation:true)
try check("开通前无需代理内核且同时阻断公网IPv4与IPv6",waitingPF.contains("chenglu_fail_closed") && waitingPF.contains("chenglu_ipv6") && !waitingPF.contains("chenglu_node") && !waitingPF.contains("chenglu_tun") && !waitingPF.contains("chenglu_bootstrap"))
try check("开通前保留IPv4局域网但不放行公网DNS",waitingPF.contains("192.168.0.0/16") && waitingPF.range(of:"chenglu_dns")!.lowerBound<waitingPF.range(of:"chenglu_exception")!.lowerBound)
rejects("空出口不能冒充普通防护会话") {_ = try PFPolicy.render(endpoints:[],tunnel:nil,allowLAN:true,exceptions:[])}
rejects("开通前不得混入公共直连例外") {_ = try PFPolicy.render(endpoints:[],tunnel:nil,allowLAN:true,exceptions:["8.8.8.8/32"],preactivation:true)}
rejects("开通前不得开放TUN或暂停直连") {_ = try PFPolicy.render(endpoints:[],tunnel:"utun199",allowLAN:true,exceptions:[],paused:true,preactivation:true)}
rejects("开通前不得混入任意节点放行") {_ = try PFPolicy.render(endpoints:[endpoint],tunnel:nil,allowLAN:true,exceptions:[],preactivation:true)}
let bootstrapPF=try PFPolicy.render(endpoints:[],tunnel:nil,allowLAN:true,exceptions:[],preactivation:true,bootstrap:true)
try check("启动解析只放行固定HTTPS端点与后台身份",bootstrapPF.contains("proto tcp to 1.1.1.1 port 443 user 0 group 59991") && !bootstrapPF.contains("chenglu_paused_ipv4"))
rejects("常规防护不允许额外启动解析口") {_ = try PFPolicy.render(endpoints:[endpoint],tunnel:nil,allowLAN:true,exceptions:[],bootstrap:true)}
let resolverArgs=try BootstrapResolverPolicy.arguments(host:"node.example.test",interface:"en0")
try check("启动解析固定目的并禁用curlrc代理与重定向",resolverArgs.first=="-q" && resolverArgs.contains("cloudflare-dns.com:443:1.1.1.1") && resolverArgs.contains("=https") && !resolverArgs.contains("-L") && !resolverArgs.contains("-k") && resolverArgs.last!.contains("name=node.example.test"))
rejects("解析不接受URL或参数注入") {_ = try BootstrapResolverPolicy.arguments(host:"--proxy=https://evil.test",interface:"en0")}
rejects("解析不接受其他TUN接口") {_ = try BootstrapResolverPolicy.arguments(host:"node.example.test",interface:"utun9")}
func dnsAnswer(_ answers:[[String:Any]],question:String="node.example.test.",truncated:Bool=false)throws->Data {try JSONSerialization.data(withJSONObject:["Status":0,"TC":truncated,"Question":[["name":question,"type":1]],"Answer":answers])}
let aRecord:[String:Any]=["name":"edge.example.test.","type":1,"TTL":60,"data":"203.0.113.9"]
let cname:[String:Any]=["name":"node.example.test.","type":5,"TTL":60,"data":"edge.example.test."]
try check("启动解析只采用匹配问题的别名链IPv4",try BootstrapResolverPolicy.addresses(dnsAnswer([cname,aRecord]),host:"node.example.test")==["203.0.113.9"])
rejects("忽略无关域名伪造A记录") {_ = try BootstrapResolverPolicy.addresses(dnsAnswer([aRecord]),host:"node.example.test")}
rejects("DNS问题不匹配不得建立出口") {_ = try BootstrapResolverPolicy.addresses(dnsAnswer([cname,aRecord],question:"evil.test."),host:"node.example.test")}
rejects("截断DNS响应不得建立出口") {_ = try BootstrapResolverPolicy.addresses(dnsAnswer([cname,aRecord],truncated:true),host:"node.example.test")}
rejects("DNS别名循环必须终止") {_ = try BootstrapResolverPolicy.addresses(dnsAnswer([cname,["name":"edge.example.test.","type":5,"TTL":60,"data":"node.example.test."]]),host:"node.example.test")}
print("\(passed) checks passed including pre-activation and bootstrap boundaries")
try PrivateFiles.write(Data(waitingPF.utf8),to:fixture.appendingPathComponent("preactivation.pf"))
try PrivateFiles.write(Data(bootstrapPF.utf8),to:fixture.appendingPathComponent("bootstrap.pf"))
try PrivateFiles.write(Data(pausedPF.utf8),to:fixture.appendingPathComponent("paused.pf"))

let agentPlan=BusinessAgentPlan(node:URL(fileURLWithPath:"/Applications/澄路 test.app/Contents/Resources/node"),folder:URL(fileURLWithPath:"/Users/test/Library/Application Support/Chenglu/business"),userHome:URL(fileURLWithPath:"/Users/test"),port:19443)
let agentPlist=try agentPlan.propertyList()
let agentData=try PropertyListSerialization.data(fromPropertyList:agentPlist,format:.xml,options:0)
try check("后台启动参数保留空格且不经过shell",(agentPlist["ProgramArguments"] as? [String])==[agentPlan.node.path,agentPlan.server.path])
try check("业务后台由用户域运行并由系统看护",agentPlist["UserName"]==nil && agentPlist["GroupName"]==nil && agentPlist["KeepAlive"] as? Bool==true && agentPlist["ThrottleInterval"] as? Int==5)
try check("后台启动项可识别本实例",agentPlan.owns(agentData))
let qaPlan=BusinessAgentPlan(node:agentPlan.node,folder:URL(fileURLWithPath:"/Users/test/Library/Application Support/ChengluValidation/business"),userHome:agentPlan.userHome,port:19443)
try check("不同数据目录使用独立后台标识",qaPlan.label != agentPlan.label && !qaPlan.owns(agentData))
var injectedAgent=agentPlist;var injectedEnv=agentPlist["EnvironmentVariables"] as! [String:String];injectedEnv["NODE_OPTIONS"]="--require /tmp/foreign.js";injectedAgent["EnvironmentVariables"]=injectedEnv
try check("不接管带额外执行环境的启动项",!agentPlan.owns(try PropertyListSerialization.data(fromPropertyList:injectedAgent,format:.xml,options:0)))
injectedAgent=agentPlist;injectedAgent["UserName"]="root"
try check("不接管要求root身份的业务启动项",!agentPlan.owns(try PropertyListSerialization.data(fromPropertyList:injectedAgent,format:.xml,options:0)))
rejects("业务启动计划拒绝特权端口") {_ = try BusinessAgentPlan(node:agentPlan.node,folder:agentPlan.folder,userHome:agentPlan.userHome,port:80).propertyList()}
print("\(passed) checks passed including business background configuration")

let agentFiles=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-agent-files-"+UUID().uuidString)
try PrivateFiles.directory(agentFiles)
defer{try? FileManager.default.removeItem(at:agentFiles)}
let ownedAgent=agentFiles.appendingPathComponent("owned.plist")
try PrivateFiles.write(agentData,to:ownedAgent)
try check("后台文件只接受本用户的普通独占文件",try agentPlan.validateFile(ownedAgent))
let symbolicAgent=agentFiles.appendingPathComponent("symbolic.plist")
try FileManager.default.createSymbolicLink(at:symbolicAgent,withDestinationURL:ownedAgent)
rejects("后台启动项拒绝符号链接") {_ = try agentPlan.validateFile(symbolicAgent)}
let linkedAgent=agentFiles.appendingPathComponent("linked.plist")
try FileManager.default.linkItem(at:ownedAgent,to:linkedAgent)
rejects("后台启动项拒绝共享硬链接") {_ = try agentPlan.validateFile(ownedAgent)}
print("\(passed) checks passed including background file ownership")

try check("旧后台端口识别要求唯一的当前用户进程",BusinessAgentPlan.listenerPID("p1234\nu501\n",uid:501)==1234)
try check("旧后台不选择其他用户的监听进程",BusinessAgentPlan.listenerPID("p1234\nu502\n",uid:501)==nil)
try check("旧后台不猜测多个监听进程中的一个",BusinessAgentPlan.listenerPID("p1234\nu501\np2345\nu501\n",uid:501)==nil)
print("\(passed) checks passed including legacy background identity")

let wifiUntil=Date(timeIntervalSince1970:1600)
try check("认证暂停在双时钟期限内保持有效",!CaptivePolicy.expired(until:wifiUntil,deadline:700,now:Date(timeIntervalSince1970:1200),continuousNow:300))
try check("时钟向后调整不能延长认证暂停",CaptivePolicy.expired(until:wifiUntil,deadline:700,now:Date(timeIntervalSince1970:100),continuousNow:700))
try check("墙上时钟到期立即结束认证暂停",CaptivePolicy.expired(until:wifiUntil,deadline:700,now:wifiUntil,continuousNow:300))
try check("后台重启后缺少连续时钟租约不继续暂停",CaptivePolicy.expired(until:wifiUntil,deadline:nil,now:Date(timeIntervalSince1970:1200),continuousNow:300))
rejects("认证DNS拒绝回环和IPv6") {try CaptivePolicy.validateResolvers(["127.0.0.1","::1"])}
rejects("认证DNS拒绝fake-IP范围") {try CaptivePolicy.validateResolvers(["198.18.0.1"])}
rejects("认证DNS缺失不猜测路由器地址") {try CaptivePolicy.validateResolvers([])}
let wifiPF=try PFPolicy.render(endpoints:[endpoint],tunnel:GuardConfig.tunnel,allowLAN:true,exceptions:[],paused:true,captiveResolvers:["192.168.1.1"])
try check("认证DNS只放行当前解析器和内核身份",wifiPF.contains("to 192.168.1.1 port 53 user 0 group 59991"))
try check("认证DNS例外位于默认物理DNS阻断前",wifiPF.range(of:"chenglu_wifi_dns")!.lowerBound < wifiPF.range(of:"chenglu_dns")!.lowerBound)
try check("认证暂停仍优先阻断IPv6",wifiPF.range(of:"chenglu_ipv6")!.lowerBound < wifiPF.range(of:"chenglu_wifi_dns")!.lowerBound)
rejects("完整防护不能携带认证DNS放行") {_ = try PFPolicy.render(endpoints:[endpoint],tunnel:GuardConfig.tunnel,allowLAN:true,exceptions:[],captiveResolvers:["192.168.1.1"])}
let wifiConfig=try GuardConfig.make(nodes:safeNodes,endpoints:[endpoint],options:GuardOptions(),secret:String(repeating:"s",count:48),interface:"en0",paused:true,captiveResolvers:["192.168.1.1"])
let wifiObject=try dictionary(wifiConfig),wifiDNS=wifiObject["dns"] as! [String:Any]
try check("认证解析明确使用当前网络DNS直连",wifiDNS["nameserver"] as? [String]==["udp://192.168.1.1#DIRECT"])
try check("Claude域名解析在认证期仍经代理",(wifiDNS["nameserver-policy"] as? [String:[String]])?["+.claude.ai"]==["https://1.1.1.1/dns-query#"+ConfigFactory.choice])
try check("认证模式没有改变Claude代理与普通直连规则",wifiObject["rules"] as? [String]==pausedRules)
rejects("内核完整防护配置拒绝认证DNS") {_ = try GuardConfig.make(nodes:safeNodes,endpoints:[endpoint],options:GuardOptions(),secret:String(repeating:"s",count:48),interface:"en0",captiveResolvers:["192.168.1.1"])}
try PrivateFiles.write(wifiConfig,to:fixture.appendingPathComponent("wifi.json"))
try PrivateFiles.write(Data(wifiPF.utf8),to:fixture.appendingPathComponent("wifi.pf"))
print("\(passed) checks passed including captive Wi-Fi policy")

let clockBase=ISO8601DateFormatter().date(from:"2026-12-04T00:00:00Z")!
let clockHeader="HTTP/1.1 200 OK\r\nDate: Fri, 04 Dec 2026 00:00:00 GMT\r\nAge: 0\r\n\r\n"
let clockOne=try ClockPolicy.sample(source:"cloudflare",headers:clockHeader,startedAt:clockBase.addingTimeInterval(-61),receivedAt:clockBase.addingTimeInterval(-60),roundTrip:1)
let clockTwo=try ClockPolicy.sample(source:"google",headers:clockHeader.replacingOccurrences(of:"00:00:00",with:"00:00:01"),startedAt:clockBase.addingTimeInterval(-60),receivedAt:clockBase.addingTimeInterval(-59),roundTrip:1)
let clockReference=try ClockPolicy.combine([clockOne,clockTwo],now:clockBase.addingTimeInterval(-58),continuous:100)
try check("两个独立HTTPS时间来源推算出一致偏差",abs(clockReference.offset-61)<0.001 && clockReference.uncertainty==1)
try check("秒级时间戳与往返时间进入测量误差",clockOne.lowerOffset==60 && clockOne.upperOffset==62)
try check("目标时间按连续时钟推进",try clockReference.projected(at:103)==clockReference.referenceAt.addingTimeInterval(3))
rejects("过期时间测量不能用于校准") {_ = try clockReference.projected(at:116)}
rejects("时钟测量不能跨连续时钟回退") {_ = try clockReference.projected(at:99)}
rejects("相同来源不能冒充交叉检查") {_ = try ClockPolicy.combine([clockOne,clockOne],now:clockBase.addingTimeInterval(-58),continuous:100)}
let clockConflict=ClockSample(source:"google",serverDate:clockBase.addingTimeInterval(30),receivedAt:clockBase.addingTimeInterval(-59),roundTrip:1)
rejects("两个时间来源矛盾时拒绝校准") {_ = try ClockPolicy.combine([clockOne,clockConflict],now:clockBase.addingTimeInterval(-58),continuous:100)}
rejects("跨批次陈旧时间结果不能复用") {_ = try ClockPolicy.combine([clockOne,clockTwo],now:clockBase,continuous:100)}
for (name,header) in [
    ("缓存时间响应",clockHeader.replacingOccurrences(of:"Age: 0",with:"Age: 10")),
    ("重复Date响应头",clockHeader.replacingOccurrences(of:"Age: 0",with:"Date: Fri, 04 Dec 2026 00:00:00 GMT")),
    ("重定向时间来源",clockHeader.replacingOccurrences(of:"200 OK",with:"302 Found")),
    ("无效日历日期",clockHeader.replacingOccurrences(of:"04 Dec",with:"35 Dec"))
] {rejects("拒绝"+name) {_ = try ClockPolicy.sample(source:"cloudflare",headers:header,startedAt:clockBase.addingTimeInterval(-61),receivedAt:clockBase.addingTimeInterval(-60),roundTrip:1)}}
rejects("测量期间系统时间跳变被拒绝") {_ = try ClockPolicy.sample(source:"google",headers:clockHeader,startedAt:clockBase.addingTimeInterval(-100),receivedAt:clockBase,roundTrip:1)}
rejects("延迟过大的时间样本被拒绝") {_ = try ClockPolicy.sample(source:"google",headers:clockHeader,startedAt:clockBase.addingTimeInterval(-5),receivedAt:clockBase,roundTrip:5)}
let farSamples=ClockPolicy.sources.map{ClockSample(source:$0,serverDate:clockBase,receivedAt:clockBase.addingTimeInterval(-90000),roundTrip:1)}
rejects("超过24小时的偏差不自动校准") {_ = try ClockPolicy.combine(farSamples,now:clockBase.addingTimeInterval(-89999),continuous:100)}
let connectHeaders="HTTP/1.1 200 Connection established\r\nDate: Thu, 03 Dec 2026 00:00:00 GMT\r\n\r\n"+clockHeader
try check("只采用TLS目标响应而非代理CONNECT的日期",try ClockPolicy.sample(source:"cloudflare",headers:connectHeaders,startedAt:clockBase.addingTimeInterval(-61),receivedAt:clockBase.addingTimeInterval(-60),roundTrip:1).serverDate==clockBase)
let clockArgs=try ClockPolicy.arguments(source:"google",proxyPort:18790,nonce:UUID().uuidString)
try check("时间请求禁用curlrc并固定HTTPS及本机代理",clockArgs.first=="-q" && clockArgs.contains("=https") && clockArgs.contains("http://127.0.0.1:18790") && !clockArgs.contains("--insecure") && !clockArgs.contains("--location"))
rejects("调用方不能注入时间来源URL") {_ = try ClockPolicy.arguments(source:"http://example.test",proxyPort:18790,nonce:UUID().uuidString)}

// Failure policies exercise OS readback decisions without changing the host network.
var watchdog=FirewallWatchdog(),watchdogCalls=0
try check("空闲会话不读取系统规则",try !watchdog.inspect(desired:"idle",now:0){watchdogCalls+=1;return true} && watchdogCalls==0)
for (index,mode) in ["protected","blocked","paused","preactivation","captive"].enumerated() {
    try check("规则巡检覆盖"+mode,try watchdog.inspect(desired:mode,now:Double(index*10)){watchdogCalls+=1;return true})
}
try check("规则巡检按连续时钟节流",try !watchdog.inspect(desired:"blocked",now:49){fatalError("unexpected read")})
rejects("规则缺失使巡检失败") {_ = try watchdog.inspect(desired:"blocked",now:50){false}}
try check("规则缺失后按周期重试",try watchdog.inspect(desired:"blocked",now:60){true})
rejects("系统读取错误不视为防护成功") {_ = try watchdog.inspect(desired:"protected",now:70){throw ChengluError.message("injected PF failure")}}
try check("睡眠跨越巡检周期后立即检查",try watchdog.inspect(desired:"blocked",now:1000){true})
try check("连续时间异常回退时重新核对",try watchdog.inspect(desired:"protected",now:1){true})
rejects("无效巡检时钟不能跳过检查") {_ = try watchdog.inspect(desired:"blocked",now:.nan){true}}
_ = try watchdog.inspect(desired:"idle",now:2){fatalError("idle must not read")}
try check("空闲后新会话立即巡检",try watchdog.inspect(desired:"blocked",now:3){true})
func dnsSnapshot(_ values:[String:[String:Any]])throws->Data {try PropertyListSerialization.data(fromPropertyList:values,format:.binary,options:0)}
let dnsOriginal=try dnsSnapshot(["wifi":["ServerAddresses":["192.168.1.1"],"SearchDomains":["old.test"]],"ethernet":[:]])
let dnsApplied=try dnsSnapshot(["wifi":["ServerAddresses":["127.0.0.1"]],"ethernet":["ServerAddresses":["127.0.0.1"]]])
try check("未接管DNS时允许空快照",try DNSRecoveryPolicy.snapshots(original:nil,applied:nil).0.isEmpty)
rejects("DNS恢复拒绝单边缺失快照") {_ = try DNSRecoveryPolicy.snapshots(original:dnsOriginal,applied:nil)}
rejects("DNS恢复拒绝损坏快照") {_ = try DNSRecoveryPolicy.snapshots(original:Data("broken".utf8),applied:dnsApplied)}
let wrongDNSShape=try PropertyListSerialization.data(fromPropertyList:["array"],format:.binary,options:0)
rejects("DNS恢复拒绝错误快照结构") {_ = try DNSRecoveryPolicy.snapshots(original:wrongDNSShape,applied:dnsApplied)}
rejects("DNS恢复拒绝服务集合不一致") {_ = try DNSRecoveryPolicy.snapshots(original:dnsOriginal,applied:dnsSnapshot(["wifi":["ServerAddresses":["127.0.0.1"]]]))}
rejects("DNS恢复拒绝非本应用写入快照") {_ = try DNSRecoveryPolicy.snapshots(original:dnsSnapshot(["wifi":[:]]),applied:dnsSnapshot(["wifi":["ServerAddresses":["1.1.1.1"]]]))}
let dnsRestore=try DNSRecoveryPolicy.restoration(original:dnsOriginal,applied:dnsApplied,current:["wifi":["ServerAddresses":["127.0.0.1"],"SearchDomains":["new.test"]],"ethernet":["ServerAddresses":["127.0.0.1"]]])
try check("DNS恢复原服务器且保留其他设置改动",(dnsRestore["wifi"]?["ServerAddresses"] as? [String])==["192.168.1.1"] && (dnsRestore["wifi"]?["SearchDomains"] as? [String])==["new.test"])
try check("原自动DNS恢复时移除显式服务器",dnsRestore["ethernet"] != nil && dnsRestore["ethernet"]?["ServerAddresses"]==nil)
try check("DNS恢复不覆盖其他软件新服务器",try DNSRecoveryPolicy.restoration(original:dnsOriginal,applied:dnsApplied,current:["wifi":["ServerAddresses":["9.9.9.9"]]]).isEmpty)
try check("已删除网络服务不凭空重建",try DNSRecoveryPolicy.restoration(original:dnsOriginal,applied:dnsApplied,current:[:]).isEmpty)
try DNSRecoveryPolicy.verify(expected:dnsRestore,actual:dnsRestore)
try check("DNS读回与写入配置一致",true)
rejects("DNS读回不同保留故障状态") {try DNSRecoveryPolicy.verify(expected:dnsRestore,actual:["wifi":["ServerAddresses":["8.8.8.8"]],"ethernet":[:]])}
rejects("DNS写入期间服务消失不能报告成功") {try DNSRecoveryPolicy.verify(expected:dnsRestore,actual:[:])}

let prepNow=Date(),prepProfile=UUID(),prepDevice=UUID().uuidString,prepNonce=UUID().uuidString
var prepStatus=GuardStatus();prepStatus.phase="protected";prepStatus.firewallLoaded=true;prepStatus.ipv6Blocked=true;prepStatus.dnsApplied=true;prepStatus.checkedAt=prepNow;prepStatus.exitIPv4="203.0.113.7"
try check("准备清单只接受已读回的完整连接状态",PreparationPolicy.connection(prepStatus,reachable:true,now:prepNow) == .ready)
try check("后台不可达不能沿用旧连接通过",PreparationPolicy.connection(prepStatus,reachable:false,now:prepNow) == .unknown)
prepStatus.phase="paused"
try check("暂停不算准备完成",PreparationPolicy.connection(prepStatus,reachable:true,now:prepNow) == .attention)
prepStatus.phase="protected";prepStatus.dnsApplied=false
try check("DNS未确认不显示完整连接",PreparationPolicy.connection(prepStatus,reachable:true,now:prepNow) == .unknown)
prepStatus.dnsApplied=true;prepStatus.checkedAt=prepNow.addingTimeInterval(-91)
try check("过期健康请求不显示连接就绪",PreparationPolicy.connection(prepStatus,reachable:true,now:prepNow) == .unknown)
prepStatus.checkedAt=prepNow.addingTimeInterval(61)
try check("未来健康时间不能当新检查",PreparationPolicy.connection(prepStatus,reachable:true,now:prepNow) == .unknown)
var prepReport=DoctorReport();prepReport.profileID=prepProfile;prepReport.guardGeneration="session-one";prepReport.startedAt=prepNow.addingTimeInterval(-3);prepReport.completedAt=prepNow;prepReport.items=DoctorCatalog.initial()
func prepCurrent(_ reports:[DoctorReport])->DoctorReport? {PreparationPolicy.report(reports,profileID:prepProfile,generation:"session-one",now:prepNow)}
try check("完整当前报告可用于准备状态",prepCurrent([prepReport])?.id==prepReport.id)
try check("含未检测的报告不涂成通过",PreparationPolicy.reportState(prepReport) == .unknown)
prepReport.items[0].verdict = .warning
try check("准备清单保留检查提醒",PreparationPolicy.reportState(prepReport) == .attention)
for i in prepReport.items.indices {prepReport.items[i].verdict = .pass}
try check("全项通过才确认检查步骤",PreparationPolicy.reportState(prepReport) == .ready)
var oldPrep=prepReport;oldPrep.profileID=UUID()
try check("其他出口报告不作为当前结果",prepCurrent([oldPrep])==nil)
oldPrep=prepReport;oldPrep.guardGeneration="old-session"
try check("重连后旧会话报告失效",prepCurrent([oldPrep])==nil)
oldPrep=prepReport;oldPrep.profileID=nil;oldPrep.guardGeneration=nil
try check("旧版无上下文报告不冒充当前检查",prepCurrent([oldPrep])==nil)
oldPrep=prepReport;oldPrep.startedAt=prepNow.addingTimeInterval(-1000);oldPrep.completedAt=prepNow.addingTimeInterval(-901)
try check("超过15分钟报告需要重测",prepCurrent([oldPrep])==nil)
oldPrep=prepReport;oldPrep.completedAt=prepNow.addingTimeInterval(61)
try check("未来完成时间报告被拒绝",prepCurrent([oldPrep])==nil)
oldPrep=prepReport;oldPrep.items.removeLast()
try check("缺项报告不能算完整准备检查",prepCurrent([oldPrep])==nil)
let prepBase:[String:Any] = ["schema":1,"topic":"device-preparation","mode":"local-sandbox","deviceId":prepDevice,"nonce":prepNonce,"issuedAt":prepNow.timeIntervalSince1970*1000,"expiresAt":prepNow.addingTimeInterval(60).timeIntervalSince1970*1000,"license":["id":UUID().uuidString,"expiresAt":prepNow.addingTimeInterval(3600).timeIntervalSince1970*1000],"accountRequired":true,"accountAssigned":false,"availableExits":0]
func prepSigned(_ changes:[String:Any]=[:])throws->SignedEnvelope {var obj=prepBase;for(k,v)in changes{obj[k]=v};let bytes=try JSONSerialization.data(withJSONObject:obj);return SignedEnvelope(payload:bytes.base64EncodedString(),signature:try signingKey.signature(for:bytes).base64EncodedString(),keyId:"test")}
func prepVerify(_ changes:[String:Any]=[:])throws->PreparationBusiness {try PreparationBusiness.verify(prepSigned(changes),keyPEM:pem,deviceID:prepDevice,nonce:prepNonce,now:prepNow)}
let prepVerified=try prepVerify()
try check("签名准备状态保留待交付事实",prepVerified.accountRequired && !prepVerified.accountAssigned && prepVerified.availableExits==0)
try check("准备状态缓存过期或换设备立即失效",!prepVerified.valid(deviceID:prepDevice,now:prepNow.addingTimeInterval(60)) && !prepVerified.valid(deviceID:UUID().uuidString,now:prepNow) && !prepVerified.valid(deviceID:prepDevice,now:prepNow.addingTimeInterval(-61)))
rejects("准备状态拒绝其他请求nonce") {_ = try prepVerify(["nonce":UUID().uuidString])}
rejects("准备状态拒绝其他设备") {_ = try prepVerify(["deviceId":UUID().uuidString])}
rejects("准备状态不能复用其他签名主题") {_ = try prepVerify(["topic":"device-notifications"])}
rejects("准备状态拒绝超时响应") {_ = try prepVerify(["expiresAt":prepNow.addingTimeInterval(-1).timeIntervalSince1970*1000])}
rejects("准备状态拒绝无界有效期") {_ = try prepVerify(["expiresAt":prepNow.addingTimeInterval(61).timeIntervalSince1970*1000])}
rejects("准备状态拒绝出口数越界") {_ = try prepVerify(["availableExits":6])}
rejects("没有账号权益不能报告已交付") {_ = try prepVerify(["accountRequired":false,"accountAssigned":true])}
rejects("准备响应不能比授权更晚失效") {_ = try prepVerify(["license":["id":UUID().uuidString,"expiresAt":prepNow.addingTimeInterval(30).timeIntervalSince1970*1000]])}
let prepEnvelope=try prepSigned()
rejects("准备状态拒绝签名篡改") {_ = try PreparationBusiness.verify(SignedEnvelope(payload:prepEnvelope.payload,signature:Data(repeating:0,count:64).base64EncodedString(),keyId:"test"),keyPEM:pem,deviceID:prepDevice,nonce:prepNonce,now:prepNow)}
print("\(passed) checks passed including preparation workflow")

let serviceIdentity=ServiceComponentIdentity(helper:Data("helper".utf8),engine:Data("engine".utf8))
let matchingService:[String:Any]=["phase":"idle","serviceExecutableDigest":serviceIdentity.helper,"serviceEngineDigest":serviceIdentity.engine]
try check("缺少系统服务时需要安装",serviceIdentity.requiresInstall(nil))
try check("相同后台组件无需重装",!serviceIdentity.requiresInstall(matchingService))
var activeMatchingService=matchingService;activeMatchingService["phase"]="protected"
try check("当前组件的活动会话保持运行",!serviceIdentity.requiresInstall(activeMatchingService))
try check("旧后台缺少组件摘要时在空闲期升级",serviceIdentity.requiresInstall(["phase":"idle"]))
var oldHelper=matchingService;oldHelper["serviceExecutableDigest"]="old"
try check("后台程序不同需升级",serviceIdentity.requiresInstall(oldHelper))
var oldEngine=matchingService;oldEngine["serviceEngineDigest"]="old"
try check("内核不同也需升级",serviceIdentity.requiresInstall(oldEngine))
rejects("不会在旧组件的活动会话中覆盖服务"){_ = try serviceIdentity.requiresInstall(["phase":"protected"])}
rejects("未知后台状态不能视为空闲安装"){_ = try serviceIdentity.requiresInstall([:])}
print("\(passed) checks passed including service component identity")

let uninstallOriginal:[String:Any]=["HTTPEnable":0,"Unrelated":"preserve"]
let uninstallApplied=ProxyPlan.enabled(original:uninstallOriginal,port:18790)
let uninstallSaved:[String:[String:Any]]=["wifi":["original":uninstallOriginal,"applied":uninstallApplied]]
let uninstallExpected=try ProxyRecoveryPolicy.restoration(saved:uninstallSaved,current:["wifi":uninstallApplied],port:18790)
try check("恢复代理只还原本实例接管的设置",NSDictionary(dictionary:uninstallExpected["wifi"]!).isEqual(to:uninstallOriginal))
var changedProxy=uninstallApplied;changedProxy["HTTPProxy"]="other.proxy";changedProxy["HTTPPort"]=9999
let changedExpected=try ProxyRecoveryPolicy.restoration(saved:uninstallSaved,current:["wifi":changedProxy],port:18790)
try check("恢复代理保留第三方后来修改的整组",changedExpected["wifi"]?["HTTPProxy"] as? String=="other.proxy")
try check("已删除网络服务不写入其他服务",try ProxyRecoveryPolicy.restoration(saved:uninstallSaved,current:[:],port:18790).isEmpty)
rejects("损坏的代理备份拒绝静默跳过"){_ = try ProxyRecoveryPolicy.restoration(saved:["wifi":["original":uninstallOriginal]],current:["wifi":uninstallApplied],port:18790)}
rejects("没有澄路接管指纹的代理备份拒绝恢复"){_ = try ProxyRecoveryPolicy.restoration(saved:["wifi":["original":uninstallOriginal,"applied":[:]]],current:["wifi":uninstallApplied],port:18790)}
rejects("代理备份端口越界拒绝恢复"){_ = try ProxyRecoveryPolicy.restoration(saved:uninstallSaved,current:[:],port:0)}
try ProxyRecoveryPolicy.verify(expected:uninstallExpected,actual:uninstallExpected)
try check("代理恢复读回匹配通过",true)
rejects("代理读回仍是接管设置时不删除备份"){try ProxyRecoveryPolicy.verify(expected:uninstallExpected,actual:["wifi":uninstallApplied])}
rejects("代理读回服务丢失时保留备份"){try ProxyRecoveryPolicy.verify(expected:uninstallExpected,actual:[:])}

// Exercise cleanup against real disposable files: every pre-cleanup failure
// must retain the offline journal, component and registration for recovery.
let removalFolder=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-removal-"+UUID().uuidString)
try FileManager.default.createDirectory(at:removalFolder,withIntermediateDirectories:false)
defer{try? FileManager.default.removeItem(at:removalFolder)}
for failing in ["validate","stop","restore","verify","registration","socket","files","final",""] {
    let folder=removalFolder.appendingPathComponent(failing.isEmpty ? "success" : failing)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    let journal=folder.appendingPathComponent("journal"),helper=folder.appendingPathComponent("helper"),registration=folder.appendingPathComponent("registration"),socket=folder.appendingPathComponent("socket"),tool=folder.appendingPathComponent("recovery-tool")
    for f in [journal,helper,registration,socket,tool]{try Data("fixture".utf8).write(to:f)}
    var stopped=false,restored=false,verified=false,completed=false
    func fault(_ stage:String)throws {if stage==failing{throw ChengluError.message("injected "+stage)}}
    func executeRemoval()throws {
        try ServiceRemoval(validate:{try fault("validate")},stop:{try fault("stop");stopped=true},restore:{assert(stopped);try fault("restore");restored=true},verifyRestored:{assert(restored);try fault("verify");verified=true},removeRegistration:{assert(verified);try fault("registration");try FileManager.default.removeItem(at:registration)},removeSocket:{assert(verified);try fault("socket");try FileManager.default.removeItem(at:socket)},removeFiles:{assert(verified);try fault("files");try FileManager.default.removeItem(at:journal);try FileManager.default.removeItem(at:helper)},verifyRemoved:{try fault("final");guard !FileManager.default.fileExists(atPath:registration.path),!FileManager.default.fileExists(atPath:journal.path) else{throw ChengluError.message("not removed")}}).run()
        completed=true
    }
    do{try executeRemoval()}catch{guard !failing.isEmpty else{throw error}}
    if ["validate","stop","restore","verify"].contains(failing){try check("卸载在"+failing+"失败保留全部恢复材料",!completed && [journal,helper,registration,socket,tool].allSatisfy{FileManager.default.fileExists(atPath:$0.path)})}
    else if failing.isEmpty{try check("只有恢复确认后才完成后台清理",completed && verified && FileManager.default.fileExists(atPath:tool.path))}
    else{try check("卸载清理阶段"+failing+"失败不报告成功且保留独立工具",!completed && verified && FileManager.default.fileExists(atPath:tool.path))}
}
print("\(passed) checks passed including removal recovery")
let absentLabel="com.fengyu.chenglu.daemon"
try check("服务查询成功视为仍在运行",LaunchServicePresence.registered(code:0,output:"service",label:absentLabel))
try check("明确的系统服务不存在结果可以继续",!LaunchServicePresence.registered(code:113,output:"Bad request.\nCould not find service \""+absentLabel+"\" in domain for system\n",label:absentLabel))
rejects("权限错误不冒充服务不存在"){_ = try LaunchServicePresence.registered(code:1,output:"Operation not permitted",label:absentLabel)}
rejects("其他服务不存在不证明本服务停止"){_ = try LaunchServicePresence.registered(code:113,output:"Could not find service \"other\" in domain for system",label:absentLabel)}
rejects("模糊的非零退出码不能进入卸载清理"){_ = try LaunchServicePresence.registered(code:113,output:"Bad request.",label:absentLabel)}
try check("明确的当前用户域缺失结果可确认业务后台停止",!LaunchServicePresence.registered(code:113,output:"Bad request.\nCould not find service \""+absentLabel+"\" in domain for user gui: 501\n",label:absentLabel,domain:"user gui: 501"))
rejects("其他用户域缺失不证明当前业务后台停止"){_ = try LaunchServicePresence.registered(code:113,output:"Could not find service \""+absentLabel+"\" in domain for user gui: 502",label:absentLabel,domain:"user gui: 501")}
print("\(passed) checks passed including service presence")


let globalConfig=try dictionary(GuardConfig.make(nodes:[["name":"all-web","type":"ss","server":"8.8.8.8","port":8388,"cipher":"2022-blake3-aes-256-gcm","password":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="]],endpoints:[endpoint],options:GuardOptions(),secret:String(repeating:"s",count:40),interface:"en0"))
let globalRules=globalConfig["rules"] as! [String]
try check("全局公网只落入同一出口且不含域名或进程分流",globalRules.last=="MATCH,"+ConfigFactory.choice && !globalRules.contains(where:{$0.hasPrefix("DOMAIN") || $0.hasPrefix("PROCESS")}))
try check("全局规则只有局域网可直连",globalRules.filter{$0.contains(",DIRECT,")}.allSatisfy{$0.hasPrefix("IP-CIDR,") && (PFPolicy.lan+["224.0.0.251/32"]).contains(String($0.split(separator:",")[1]))})
rejects("系统选项拒绝公网直连绕行"){var o=GuardOptions();o.exceptions=["8.8.8.8/32"];try o.validate()}
rejects("PF也拒绝公网直连绕行"){_ = try PFPolicy.render(endpoints:[endpoint],tunnel:nil,allowLAN:false,exceptions:["8.8.8.8/32"])}
try check("保留私有局域网例外",try PFPolicy.render(endpoints:[endpoint],tunnel:nil,allowLAN:false,exceptions:["192.168.1.0/24"]).contains("192.168.1.0/24"))
try check("未知时区不判定通过",ExitTimezone.matches("No/Such_Zone")==nil)
let summer=ISO8601DateFormatter().date(from:"2026-07-01T12:00:00Z")!,winter=ISO8601DateFormatter().date(from:"2026-01-01T12:00:00Z")!
try check("夏令时按实际偏移比较",ExitTimezone.matches("America/New_York",system:TimeZone(secondsFromGMT:-14400)!,at:summer)==true)
try check("冬季不复用夏令时结果",ExitTimezone.matches("America/New_York",system:TimeZone(secondsFromGMT:-14400)!,at:winter)==false)
try check("同偏移时区别名可判一致",ExitTimezone.matches("Asia/Tokyo",system:TimeZone(identifier:"Asia/Seoul")!,at:summer)==true)
try check("允许官方Claude桌面端深链",ClaudeLaunchPolicy.allows(URL(string:"claude://claude.ai/new")!))
try check("允许官方邮件HTTPS链接",ClaudeLaunchPolicy.allows(URL(string:"https://claude.ai/magic-link?token=test")!))
for bad in ["https://claude.ai.evil.test/login","https://user@claude.ai/login","https://claude.ai:444/login","claude://code/new?folder=/tmp","javascript:alert(1)"] {try check("拒绝非目标Claude跳转",!ClaudeLaunchPolicy.allows(URL(string:bad)!))}
print("\(passed) checks passed including global egress, timezone and Claude handoff")
let screenedNode:[String:Any] = ["name":"screened","type":"ss","server":"8.8.8.8","port":8388,"cipher":"aes-256-gcm","password":"fixture"]
let untestedNode:[String:Any] = ["name":"untested","type":"ss","server":"8.8.4.4","port":8388,"cipher":"aes-256-gcm","password":"fixture2"]
let managedProvider=try JSONSerialization.data(withJSONObject:["proxies":[screenedNode,untestedNode]])
var screenedBinding=BusinessBinding(deviceID:UUID().uuidString,deviceToken:String(repeating:"t",count:40),publicKeyPEM:"fixture",exitID:"exit",revision:0)
screenedBinding.screenedIPv4="8.8.8.8"
rejects("后台节点无筛选记录不能进入内核"){_ = try ManagedScreening.filter(managedProvider,binding:screenedBinding,expectedIPv4:"8.8.8.8")}
screenedBinding.approvedNodeDigests=[try NodeScreeningPolicy.identity(NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":[screenedNode]]))[0])]
let filteredManaged=try NodePolicy.sanitize(ManagedScreening.filter(managedProvider,binding:screenedBinding,expectedIPv4:"8.8.8.8"))
try check("后台刷新不混入未经检测的新节点",filteredManaged.count==1 && filteredManaged[0]["name"] as? String=="screened")
rejects("后台IP变化不跨出口回退"){_ = try ManagedScreening.filter(managedProvider,binding:screenedBinding,expectedIPv4:"8.8.4.4")}
rejects("已检测节点删除后保持阻断"){_ = try ManagedScreening.filter(JSONSerialization.data(withJSONObject:["proxies":[untestedNode]]),binding:screenedBinding,expectedIPv4:"8.8.8.8")}
print("\(passed) checks passed including managed screening")
