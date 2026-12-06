import Foundation
var count=0
func check(_ name:String,_ value:Bool){precondition(value,name);count+=1}
var status=GuardStatus();status.phase="protected";status.mode="protected";status.firewallLoaded=true;status.ipv6Blocked=true;status.checkedAt=Date()
check("fresh rule readback",BrowserDiagnosticPolicy.ipv6Blocked(status,readable:true,unchanged:true))
check("unreachable backend",!BrowserDiagnosticPolicy.ipv6Blocked(status,readable:false,unchanged:true))
check("session changed",!BrowserDiagnosticPolicy.ipv6Blocked(status,readable:true,unchanged:false))
status.checkedAt=Date().addingTimeInterval(-91)
check("stale evidence rejected",!BrowserDiagnosticPolicy.ipv6Blocked(status,readable:true,unchanged:true))
check("failed request never passes",BrowserDiagnosticPolicy.ipv6("",unchanged:true,blocked:true).verdict == .unknown)
check("IPv6 succeeds despite rules",BrowserDiagnosticPolicy.ipv6("2001:4860:4860::8888",unchanged:true,blocked:true).verdict == .fail)
check("changed session never diagnoses current leak",BrowserDiagnosticPolicy.ipv6("2001:4860:4860::8888",unchanged:false,blocked:false).verdict == .unknown)
let profile=UUID();var browser=DoctorReport();browser.kind="独立浏览器实测";browser.profileID=profile;browser.items=[Diagnostic(id:"L6",title:"WebRTC",verdict:.fail,detail:"fixture")]
var regular=DoctorReport();regular.profileID=profile
check("ordinary report cannot hide browser failure",BrowserDiagnosticPolicy.latestBrowserReport([regular,browser],profileID:profile)?.problems==1)
check("another profile excluded",BrowserDiagnosticPolicy.latestBrowserReport([browser],profileID:UUID())==nil)
var retest=browser;retest.id="new";retest.startedAt=Date().addingTimeInterval(1);retest.items=[]
check("only later browser report supersedes",BrowserDiagnosticPolicy.latestBrowserReport([browser,regular,retest],profileID:profile)?.id=="new")
check("failed IPv6 request is a completed evidence limit, never fake pass",BrowserDiagnosticPolicy.ipv6("",unchanged:true,blocked:true).execution == .inconclusive)
let candidate="candidate:1 1 udp 100 8.8.8.8 9999 typ srflx"
check("completed matching STUN observation passes only this sample",BrowserDiagnosticPolicy.webrtc([candidate],state:"complete",expected:"8.8.8.8",unchanged:true).verdict == .pass)
check("positive mismatched candidate is a failure even on timeout",BrowserDiagnosticPolicy.webrtc([candidate],state:"timeout",expected:"1.1.1.1",unchanged:true).verdict == .fail)
let noCandidates=BrowserDiagnosticPolicy.webrtc([],state:"complete",expected:"8.8.8.8",unchanged:true)
check("empty candidate set never becomes passing",noCandidates.verdict == .unknown && noCandidates.execution == .inconclusive && !DiagnosticResolution.needsUserAction(noCandidates))
check("unsupported browser explains unavailability",BrowserDiagnosticPolicy.webrtc([],state:"unsupported",expected:"8.8.8.8",unchanged:true).execution == .unavailable)
check("test error remains actionable",DiagnosticResolution.needsUserAction(BrowserDiagnosticPolicy.webrtc([],state:"error",expected:"8.8.8.8",unchanged:true)))
check("changed session cannot produce passing or failing WebRTC verdict",BrowserDiagnosticPolicy.webrtc([candidate],state:"complete",expected:"1.1.1.1",unchanged:false).execution == .blocked)
let failure=BrowserDiagnosticPolicy.failure(startedAt:Date(),profileID:profile,generation:"fixture",reason:"检测页未回传")
check("timeout creates terminal report with explicit reason",failure.completedAt != nil && failure.items[0].execution == .blocked && failure.items[0].detail=="检测页未回传")
let payload:[String:Any]=["ipv4":"8.8.8.8","ipv6":"","candidates":[],"userAgent":"fixture","webrtcState":"timeout","ipv4State":"complete","ipv6State":"error"]
check("bounded probe outcomes accepted",BrowserLoopbackCheck.validated(payload) != nil)
var invalid=payload;invalid["webrtcState"]="pretend-passed"
check("unknown probe outcomes rejected",BrowserLoopbackCheck.validated(invalid)==nil)
print("\(count) browser diagnostic policy checks passed")
