import Foundation

var checks=0
func check(_ name:String,_ value:Bool){guard value else{fatalError(name)};checks+=1;print("PASS "+name)}
let now=Date(timeIntervalSince1970:1806796800),uid:UInt32=501
var status=GuardStatus();status.installed=true;status.owner=uid;status.phase="protected";status.firewallLoaded=true;status.ipv6Blocked=true;status.dnsApplied=true;status.checkedAt=now;status.exitIPv4="8.8.4.4";status.networkConflicts=[];status.networkConflictCheckedAt=now
func state(_ s:GuardStatus,reachable:Bool=true,busy:Bool=false)->TrayStatus{TrayStatus(s,reachable:reachable,busy:busy,owner:uid,now:now)}
let valid=state(status)
check("current owned full protection enables same-exit selection and pause",valid.canSelectLine && valid.canPause && valid.canStop && valid.showsTraffic && !valid.canResume)
check("offline IPC never claims protection or allows mutation",!state(status,reachable:false).canSelectLine && !state(status,reachable:false).canStop && !state(status,reachable:false).showsTraffic)
check("operation in flight disables network shortcuts and traffic display",!state(status,busy:true).canSelectLine && !state(status,busy:true).canPause && !state(status,busy:true).canStop && !state(status,busy:true).showsTraffic)
for field in ["owner","ipv6","dns","pf","oldHealth","futureHealth","noConflicts","staleConflicts","futureConflicts","activeConflict","ip"] {
 var s=status
 switch field {
 case "owner":s.owner=502
 case "ipv6":s.ipv6Blocked=false
 case "dns":s.dnsApplied=false
 case "pf":s.firewallLoaded=false
 case "oldHealth":s.checkedAt=now.addingTimeInterval(-91)
 case "futureHealth":s.checkedAt=now.addingTimeInterval(6)
 case "noConflicts":s.networkConflicts=nil
 case "staleConflicts":s.networkConflictCheckedAt=now.addingTimeInterval(-11)
 case "futureConflicts":s.networkConflictCheckedAt=now.addingTimeInterval(6)
 case "activeConflict":s.networkConflicts=["fixture conflict"]
 default:s.exitIPv4=nil
 }
 let r=state(s);check("unverified "+field+" hides traffic and blocks selection/pause",!r.showsTraffic && !r.canSelectLine && !r.canPause)
}
for phase in ["paused","blocked"] {
 var s=status;s.phase=phase;s.checkedAt=now.addingTimeInterval(-1000)
 check(phase+" permits recovery, never full-protection claim",state(s).canResume && state(s).canStop && !state(s).showsTraffic && !state(s).canSelectLine)
 check(phase+" cannot recover another owner",!TrayStatus(s,reachable:true,busy:false,owner:502,now:now).canResume)
}
var idle=status;idle.phase="idle"
check("idle cannot pause/resume/stop",!state(idle).canPause && !state(idle).canResume && !state(idle).canStop)
var wifi=status;wifi.phase="paused";wifi.mode="wifi-login"
check("Wi-Fi pause is explicitly distinguished",state(wifi).title=="Wi-Fi 认证暂停" && state(wifi).canResume)
var preferences=Preferences();let legacy=try JSONEncoder().encode(preferences)
check("legacy preferences retain implicit speed display",try JSONDecoder().decode(Preferences.self,from:legacy).menuBarShowsSpeed==nil)
preferences.menuBarShowsSpeed=false
check("speed preference survives serialization",try JSONDecoder().decode(Preferences.self,from:JSONEncoder().encode(preferences)).menuBarShowsSpeed==false)
print("\(checks) tray policy checks passed")
