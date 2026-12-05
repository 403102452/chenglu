import Foundation

var count=0
func check(_ name:String,_ value:Bool){guard value else{fatalError(name)};count+=1;print("PASS "+name)}
func scan(_ vpn:String="",_ routes:String="",_ processes:String="",_ own:Int32?=199,_ tunnel:String?="utun199")->[String]{NetworkConflictPolicy.reasons(vpn:vpn,routes:routes,processes:processes,ownPID:own,ownTunnel:tunnel)}
check("Disconnected VPN is not active",scan("* (Disconnected) VPN").isEmpty)
for state in ["Connected","Connecting","Disconnecting"]{check("VPN transition blocked: "+state,!scan("* ("+state+") VPN").isEmpty)}
check("split IPv4 route detected without replacing default",!scan("","0/1 10.0.0.1 UGSc utun8\n128.0/1 10.0.0.1 UGSc utun8").isEmpty)
check("IPv6 default detected",!scan("","default fe80::1 UGSc utun7").isEmpty)
check("own live tunnel excluded",scan("","default 198.18.0.1 UGSc utun199").isEmpty)
check("unknown owner of same tunnel name blocked",!scan("","default 198.18.0.1 UGSc utun199","",nil,nil).isEmpty)
check("Apple link-local unused interfaces not treated as VPN",scan("","fe80::%utun3/64 link#22 U utun3\nff02::%utun3/32 link#22 Um utun3").isEmpty)
check("physical default and LAN routes accepted",scan("","default 192.168.1.1 UGSc en0\n10/8 192.168.1.1 UGSc en0").isEmpty)
check("own engine PID excluded",scan("","","199 /Library/Application Support/Chenglu/System/versions/0.2.0/mihomo").isEmpty)
check("second engine detected even same binary path",!scan("","","200 /Library/Application Support/Chenglu/System/versions/0.2.0/mihomo").isEmpty)
check("known client process with spaces detected",!scan("","","88 /Applications/Clash Verge.app/Contents/MacOS/clash-verge").isEmpty)
check("installed app without running process not detected",scan().isEmpty)
check("unrelated similar process not blocked",scan("","","20 /Applications/MyVPNNotes.app/Contents/MacOS/editor").isEmpty)
check("shadowrocket running is conservative block",!scan("","","99 /Applications/Shadowrocket.app/Contents/MacOS/Shadowrocket").isEmpty)
print("\(count) network conflict policy checks passed")

let now=Date();var status=GuardStatus();status.owner=501;status.phase="protected";status.mode="protected";status.ipv6Blocked=true;status.firewallLoaded=true;status.dnsApplied=true;status.checkedAt=now
check("old helper without conflict evidence cannot launch",!ClaudeAccessPolicy.permits(status,uid:501,now:now))
status.networkConflicts=[];status.networkConflictCheckedAt=now
check("fresh protected status permits launch",ClaudeAccessPolicy.permits(status,uid:501,now:now))
check("other user cannot launch",!ClaudeAccessPolicy.permits(status,uid:502,now:now))
check("stale conflict observation cannot launch",!ClaudeAccessPolicy.permits(status,uid:501,now:now.addingTimeInterval(11)))
status.networkConflicts=["VPN"]
check("conflict prevents both native handoff views",!ClaudeAccessPolicy.permits(status,uid:501,now:now))
print("\(count) checks passed including native login gate")

check("Apple link-local scoped default does not block",scan("","default fe80::1 UGcIg utun0").isEmpty)
check("real addressed scoped tunnel blocks",!NetworkConflictPolicy.reasons(vpn:"",routes:"default fe80::1 UGcIg utun0",processes:"",ownPID:nil,ownTunnel:nil,addressedTunnels:["utun0"]).isEmpty)
print("\(count) total conflict checks passed")
