import Foundation
var count=0
func check(_ name:String,_ v:Bool){precondition(v,name);count+=1;print("PASS "+name)}
check("link-local IPv6 cannot supply public baseline",!SecurityCheckEvidence.globalIPv6("fe80::1"))
check("ULA and IPv4 excluded",!SecurityCheckEvidence.globalIPv6("fd00::1") && !SecurityCheckEvidence.globalIPv6("1.2.3.4"))
check("global address recognized",SecurityCheckEvidence.globalIPv6("2606:4700::1111"))
check("packet count not evaluations",SecurityCheckEvidence.packets("chenglu_dns 1000 12 960 0 0 12 960",label:"chenglu_dns")==12)
check("duplicate labels aggregated",SecurityCheckEvidence.packets("chenglu_dns 1 2 64\nchenglu_dns 1 3 80",label:"chenglu_dns")==5)
check("missing or malformed evidence rejected",SecurityCheckEvidence.packets("chenglu_dns 1 xx 64",label:"chenglu_dns")==nil && SecurityCheckEvidence.packets("other 1 3 80",label:"chenglu_dns")==nil)
check("counter resets rejected",SecurityCheckEvidence.delta(4,3)==nil)
check("kernel route interface parsed",SecurityCheckEvidence.routeInterface("route to: 1.1.1.1\n interface: utun199\n flags: <UP>")=="utun199")
check("missing or ambiguous route rejected",SecurityCheckEvidence.routeInterface("interface: utun1\ninterface: en0")==nil && SecurityCheckEvidence.routeInterface("gateway: en0")==nil)
let p:[String:Any]=["completed":true,"succeeded":false,"baselineSucceeded":true,"blockedPackets":2]
func row(_ p:[String:Any],rules:Bool=true,unchanged:Bool=true)->Diagnostic{SecurityCheckEvidence.direct(id:"L2",title:"IPv4",keys:["directIPv4"],probes:["directIPv4":p],unchanged:unchanged,rulesVerified:rules,ipv6Available:nil)}
check("combined evidence can pass scoped probe",row(p).verdict == .pass)
var q=p;q["baselineSucceeded"]=false;check("failure without usable baseline never passes",row(q).verdict == .unknown)
q=p;q["blockedPackets"]=0;check("no block hit never passes",row(q).verdict == .unknown)
q=p;q["succeeded"]=true;check("direct success overrides claimed rules and counters",row(q).verdict == .fail)
check("changed session and rules fail closed",row(p,rules:false).verdict == .unknown && row(p,unchanged:false).verdict == .unknown)
let absent=BrowserDiagnosticPolicy.ipv6("",unchanged:true,blocked:true,physicalIPv6Available:false)
check("IPv6 absent is explicit terminal applicability not pass",absent.verdict == .info && absent.execution == .unavailable)
check("positive IPv6 wins over interface assumption",BrowserDiagnosticPolicy.ipv6("2606:4700::1111",unchanged:true,blocked:true,physicalIPv6Available:false).verdict == .fail)
check("full firewall digest can pass configured-rule check",DiagnosticResolution.ruleEvidence(readable:true,connected:true,anchor:true,ipv6:true,failClosed:true,ruleSetMatches:true).verdict == .pass)
check("mismatched digest fails",DiagnosticResolution.ruleEvidence(readable:true,connected:true,anchor:true,ipv6:true,failClosed:true,ruleSetMatches:false).verdict == .fail)
var report=DoctorReport();report.completedAt=Date();report.items=[absent]
check("terminal scope is visible without claiming all passed",DiagnosticResolution.headline(report).contains("尚无通过项目"))
print("All \(count) evidence checks passed")
