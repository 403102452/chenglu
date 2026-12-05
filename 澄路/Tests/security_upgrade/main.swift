import Foundation
var checks=0
func check(_ label:String,_ result:@autoclosure ()throws->Bool)throws{guard try result() else{fatalError("FAIL "+label)};checks+=1;print("PASS "+label)}
// Information must not inflate safety passes or treat user locale as an account risk.
try check("timezone match is informational",DiagnosticEvidencePolicy.timezone(true) == .info)
try check("timezone difference is informational",DiagnosticEvidencePolicy.timezone(false) == .info)
try check("missing timezone evidence remains unknown",DiagnosticEvidencePolicy.timezone(nil) == .unknown)
try check("complete capture is information, never leak proof",DiagnosticEvidencePolicy.observation(contextUnchanged:true,captureStarted:true,seconds:60,dropped:0) == .info)
for seconds in [59.0,Double.nan,Double.infinity,-1.0] {try check("invalid capture duration is unknown",DiagnosticEvidencePolicy.observation(contextUnchanged:true,captureStarted:true,seconds:seconds,dropped:0) == .unknown)}
try check("capture loss remains unknown",DiagnosticEvidencePolicy.observation(contextUnchanged:true,captureStarted:true,seconds:60,dropped:1) == .unknown)
try check("capture missing drop count remains unknown",DiagnosticEvidencePolicy.observation(contextUnchanged:true,captureStarted:true,seconds:60,dropped:-1) == .unknown)
try check("changed session cannot validate capture",DiagnosticEvidencePolicy.observation(contextUnchanged:false,captureStarted:true,seconds:60,dropped:0) == .unknown)
try check("capture not started remains unknown",DiagnosticEvidencePolicy.observation(contextUnchanged:true,captureStarted:false,seconds:60,dropped:0) == .unknown)
try check("unresponsive direct probe never passes",DiagnosticEvidencePolicy.directProbe(contextUnchanged:true,succeeded:false) == .unknown)
try check("successful direct bypass is a failure",DiagnosticEvidencePolicy.directProbe(contextUnchanged:true,succeeded:true) == .fail)
try check("changed probe context is unknown",DiagnosticEvidencePolicy.directProbe(contextUnchanged:false,succeeded:true) == .unknown)
var informationReport=DoctorReport();informationReport.items=[Diagnostic(id:"C1",title:"时区",verdict:.info,detail:"fixture")]
try check("information neither increases pass count nor problems",informationReport.informational==1 && informationReport.passed==0 && informationReport.problems==0)
let infoRoundTrip=try JSONDecoder().decode(DoctorReport.self,from:JSONEncoder().encode(informationReport))
try check("information report persists",infoRoundTrip.informational==1)
let oldDiagnostic=Data(#"{"id":"C1","title":"时区","verdict":"提醒","detail":"旧报告","group":"一致性","method":"历史","evidence":[],"limitations":"","measuredAt":0}"#.utf8)
try check("historical warning remains readable without rewriting history",try JSONDecoder().decode(Diagnostic.self,from:oldDiagnostic).verdict == .warning)
let endpoints=[GuardEndpoint(address:"8.8.8.8",port:443,transport:"tcp")]
let awdl="pass out quick on { awdl0 llw0 } inet6 from fe80::/10 to { fe80::/10 ff02::/16 } no state label \"chenglu_awdl\""
for paused in [false,true] {
 let text=try PFPolicy.render(endpoints:endpoints,tunnel:"utun199",allowLAN:true,exceptions:[],paused:paused,claudeIPv4:["8.8.4.4"]),lines=text.components(separatedBy:.newlines)
 let ipv6=lines.firstIndex(where:{$0.contains("chenglu_ipv6")})!
 try check("AWDL exact narrow exemption directly precedes IPv6 block",lines[ipv6-1]==awdl)
 try check("IPv6 blanket block precedes all TUN passes",ipv6<lines.firstIndex(where:{$0.contains("chenglu_tun")})!)
 try check("no other IPv6 pass bypass",lines.filter{$0.hasPrefix("pass") && $0.contains("inet6")}.count==1)
 try check("persistent constant table includes fixed ranges and cached IP",text.contains("table <chenglu_claude> persist const") && PFPolicy.claudeIPv4Ranges.allSatisfy(text.contains) && text.contains("8.8.4.4/32"))
 if paused {let block=lines.firstIndex(where:{$0.contains("chenglu_claude_lock")})!;try check("Claude physical block precedes node and paused passes",block<lines.firstIndex(where:{$0.contains("chenglu_node")})! && block<lines.firstIndex(where:{$0.contains("chenglu_paused_ipv4")})!);try check("TUN may carry proxied Claude IP before physical block",lines.firstIndex(where:{$0.contains("chenglu_tun")})!<block)}
}
let node:[String:Any]=["name":"fixture","type":"http","server":"8.8.8.8","port":443]
let raw=try GuardConfig.make(nodes:[node],endpoints:endpoints,options:GuardOptions(),secret:String(repeating:"x",count:32),interface:"en0",paused:true,claudeIPv4:["8.8.4.4"])
let config=try JSONSerialization.jsonObject(with:raw) as! [String:Any],rules=config["rules"] as! [String]
try check("known CIDRs never reach MATCH DIRECT",(PFPolicy.claudeIPv4Ranges+["8.8.4.4/32"]).allSatisfy{rules.contains("IP-CIDR,\($0),\(ConfigFactory.choice),no-resolve")})
try check("required domains and Cowork protected",GuardConfig.claudeDomains.allSatisfy{rules.contains("DOMAIN-SUFFIX,\($0),\(ConfigFactory.choice)")} && rules.contains("PROCESS-NAME,Claude Cowork,\(ConfigFactory.choice)"))
try GuardConfig.validateSafety(config)
for key in ["ipv6","profile","tun","dns"] {var changed=config;changed[key]=[:];do{try GuardConfig.validateSafety(changed);fatalError("unsafe config accepted")}catch{checks+=1}}
try check("protected CmdQ preserves tray",ApplicationExitPolicy.preserveTray(protected:true,quitAuthorized:false,updateAuthorized:false))
try check("confirmed quit allowed",!ApplicationExitPolicy.preserveTray(protected:true,quitAuthorized:true,updateAuthorized:false))
try check("authorized update allowed",!ApplicationExitPolicy.preserveTray(protected:true,quitAuthorized:false,updateAuthorized:true))
try check("desktop and Cowork selected; Code not selected",NetworkRiskAction.defaultsToExit("Claude 桌面端") && NetworkRiskAction.defaultsToExit("Claude Cowork") && !NetworkRiskAction.defaultsToExit("Claude Code") && !NetworkRiskAction.defaultsToExit("Claude Code (Node)"))
print("\(checks) security upgrade checks passed; no host network operations")
func rejects(_ label:String,_ body:()throws->Void){do{try body();fatalError("accepted "+label)}catch{checks+=1;print("PASS "+label)}}
let now=Date()
try check("24-hour reputation lifetime",ReputationRenewalPolicy.lifetime==86400)
try check("renew before expiry and after outage",ReputationRenewalPolicy.due(expiry:now.addingTimeInterval(1799),now:now) && ReputationRenewalPolicy.due(expiry:now.addingTimeInterval(-3600),now:now))
try check("no expiry-only disconnect for stable exit",!ReputationRenewalPolicy.mustBlock(expected:"8.8.8.8",observed:"8.8.8.8",verdict:nil) && !ReputationRenewalPolicy.mustBlock(expected:"8.8.8.8",observed:"8.8.8.8",verdict:"unknown"))
try check("drift or explicit exclusion blocks",ReputationRenewalPolicy.mustBlock(expected:"8.8.8.8",observed:"1.1.1.1",verdict:"passed") && ReputationRenewalPolicy.mustBlock(expected:"8.8.8.8",observed:"8.8.8.8",verdict:"excluded"))
var options=GuardOptions();options.reputationExpiresAt=now.addingTimeInterval(86399);try options.validate()
options.reputationExpiresAt=now.addingTimeInterval(-1);rejects("expired receipt blocks new admission"){try options.validate()};try options.validate(allowExpiredReputation:true)
options.reputationExpiresAt=now.addingTimeInterval(90000);rejects("overlong receipt rejected"){try options.validate(allowExpiredReputation:true)}
let scan=try PFPolicy.render(endpoints:[],tunnel:nil,allowLAN:false,exceptions:[],preactivation:true,screening:endpoints)
try check("protected scan has bounded separate process identity",scan.contains("to 8.8.8.8 port 443 user 0 group 59992") && scan.contains("chenglu_fail_closed") && !scan.contains("chenglu_paused_ipv4"))
rejects("cannot mix screening exception and active TUN"){_ = try PFPolicy.render(endpoints:endpoints,tunnel:"utun199",allowLAN:false,exceptions:[],screening:endpoints)}
for name in ["Charles","Proxyman","Fiddler","Fiddler Everywhere","mitmproxy","mitmweb","mitmdump","uuservice","UUBooster","雷神加速器","迅游加速器","奇游加速器","biubiu加速器","ExitLag","verge-mihomo","mihomo-alpha","clash-rs","Mihomo Party","FlClash","Hiddify","warp-svc","1.1.1.1","zerotier-one","tailscaled","vpnagentd","PanGPS","FortiClient","EasyMonitor","ECAgent","aTrustAgent"] {
 try check("conflict "+name,!NetworkConflictPolicy.reasons(vpn:"",routes:"",processes:"50 /Applications/fixture/"+name,ownPID:nil,ownTunnel:nil).isEmpty)
}
let original:[String:Any]=["HTTPEnable":1,"HTTPProxy":"127.0.0.1","HTTPPort":9999,"ExceptionsList":["*.local"]]
let disabled=try StaleProxyPolicy.disabled(original,activeConflicts:[],reachable:{_ in false})
try check("dead localhost proxy disabled with address retained",disabled["HTTPEnable"] as? Int==0 && disabled["HTTPProxy"] as? String=="127.0.0.1")
rejects("active client prevents cleanup"){_ = try StaleProxyPolicy.disabled(original,activeConflicts:["VPN"],reachable:{_ in false})}
rejects("listening proxy is not stale"){_ = try StaleProxyPolicy.disabled(original,activeConflicts:[],reachable:{_ in true})}
rejects("PAC is not assumed stale"){_ = try StaleProxyPolicy.disabled(["ProxyAutoConfigEnable":1],activeConflicts:[],reachable:{_ in false})}
try check("undo boundary",StaleProxyPolicy.canUndo(created:now,now:now.addingTimeInterval(120)) && !StaleProxyPolicy.canUndo(created:now,now:now.addingTimeInterval(121)))
try check("undo restores original",NSDictionary(dictionary:ProxyPlan.restore(original:original,applied:disabled,current:disabled)).isEqual(to:original))
var changed=disabled;changed["HTTPPort"]=8888
try check("undo preserves another tool's later changes",ProxyPlan.restore(original:original,applied:disabled,current:changed)["HTTPPort"] as? Int==8888)
let plist=try PropertyListSerialization.propertyList(from:BrowserPolicyProfile.make(),format:nil) as! [String:Any]
let payload=(plist["PayloadContent"] as! [[String:Any]])[0]["PayloadContent"] as! [String:Any]
try check("one browser profile covers all four domains",Set(payload.keys)==Set(BrowserPolicyProfile.domains))
let firefox=BrowserPolicyProfile.preferences("org.mozilla.firefox")
try check("Firefox only relevant locked preferences",firefox["EnterprisePoliciesEnabled"] as? Bool==true && Set((firefox["Preferences"] as! [String:Any]).keys)==Set(BrowserPolicyProfile.firefoxKeys) && firefox["DisableBuiltinPDFViewer"]==nil && firefox["WebRtcIPHandling"]==nil)
try check("callback refuses arbitrary extra secrets",BrowserLoopbackCheck.validated(["ipv4":"8.8.8.8","ipv6":"","candidates":[],"userAgent":"fixture","sessionKey":"fake"])==nil)
print("\(checks) total security upgrade checks passed")
import CryptoKit
let signing=Curve25519.Signing.PrivateKey(),device=UUID().uuidString,profileID=UUID(),source=Data("fixture".utf8)
let report=NodeScreeningReport(profileID:profileID,sourceDigest:NodeScreeningPolicy.digest(source),target:.claude,measuredAt:now,results:[])
let der=Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00])+signing.publicKey.rawRepresentation
let pem="-----BEGIN PUBLIC KEY-----\n"+der.base64EncodedString()+"\n-----END PUBLIC KEY-----"
func signed(_ raw:[String:Any])throws->SignedEnvelope{let data=try JSONSerialization.data(withJSONObject:raw);return SignedEnvelope(payload:data.base64EncodedString(),signature:try signing.signature(for:data).base64EncodedString(),keyId:"fixture")}
var receipt:[String:Any]=["id":"fixture","schema":1,"topic":"claude-screening","deviceId":device,"reportId":report.id.uuidString,"sourceDigest":report.sourceDigest,"ip":"8.8.8.8","verdict":"passed","reason":"fixture","evidenceMode":"live","issuedAt":now.timeIntervalSince1970*1000,"expiresAt":(now.timeIntervalSince1970+86400)*1000]
try check("signed 24h receipt accepted",try NodeReputationReceipt.verify(signed(receipt),keyPEM:pem,deviceID:device,report:report,ip:"8.8.8.8",now:now).eligibleForConnection)
receipt["expiresAt"]=(now.timeIntervalSince1970+86401)*1000
rejects("signed receipt over 24h rejected"){_ = try NodeReputationReceipt.verify(signed(receipt),keyPEM:pem,deviceID:device,report:report,ip:"8.8.8.8",now:now)}
let trusted=ManagedExit(id:"operator",name:"fixture",expectedIPv4:"8.8.8.8",testOnly:false,source:"managed")
let managed=ManagedConfig(deviceID:device,revision:1,expiresAt:now.addingTimeInterval(60),exits:[trusted],providers:[:],licenseID:nil,mode:"website-managed")
try check("trusted managed admission uses signed origin metadata",managed.trustedManagedExit("operator"))
try check("local sandbox cannot claim operator exemption",!ManagedConfig(deviceID:device,revision:1,expiresAt:now,exits:[trusted],providers:[:],licenseID:nil).trustedManagedExit("operator"))
try check("normalized identity stable across sanitization",try NodeScreeningPolicy.identity(node)==NodeScreeningPolicy.identity(NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":[node]]))[0]))
print("\(checks) final security upgrade checks passed")
