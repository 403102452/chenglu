import Foundation

/// Evidence from active OS state, never an inventory of installed applications.
enum NetworkConflictPolicy {
    static func reasons(vpn:String,routes:String,processes:String,ownPID:Int32?,ownTunnel:String?,addressedTunnels:Set<String>=[],ownedPIDs:Set<Int32>=[])->[String] {
        var result=[String]()
        for line in vpn.components(separatedBy:.newlines) {
            if ["(Connected)","(Connecting)","(Disconnecting)"].contains(where:line.contains) {
                result.append("系统 VPN 连接处于活动或切换状态")
            }
        }
        for line in routes.components(separatedBy:.newlines) {
            let fields=line.split(whereSeparator:{$0.isWhitespace}).map(String.init)
            guard let destination=fields.first,let interface=fields.first(where:{$0.range(of:#"^(utun|tun|tap|ppp|ipsec)[0-9]+$"#,options:.regularExpression) != nil}),interface != ownTunnel else{continue}
            // macOS may keep unused link-local utun routes for system services.
            let lower=destination.lowercased()
            if lower.hasPrefix("fe80:") || lower.hasPrefix("ff") || lower.hasPrefix("169.254."){continue}
            // Apple leaves interface-scoped IPv6 defaults on link-local-only
            // utuns. Those are not a global VPN path. A real non-link address
            // on that interface makes the same scoped route relevant again.
            if destination=="default",fields.count>2,fields[2].contains("I"),!addressedTunnels.contains(interface){continue}
            result.append("其他隧道正在承载路由："+interface)
        }
        let engines:Set<String>=["mihomo","clash","clash-meta","sing-box","xray","v2ray","ss-local","sslocal","openvpn","wireguard-go","tun2socks","trojan","hysteria","charles","proxyman","fiddler","fiddler everywhere","mitmproxy","mitmweb","mitmdump","uuservice","uubooster","雷神加速器","迅游加速器","奇游加速器","biubiu加速器","exitlag","verge-mihomo","mihomo-alpha","clash-rs","mihomo party","flclash","hiddify","warp-svc","1.1.1.1","zerotier-one","tailscaled","vpnagentd","pangps","forticlient","easymonitor","ecagent","atrustagent"]
        let apps=["shadowrocket.app/","surge.app/","clashx.app/","clashx pro.app/","clash verge.app/","stash.app/","v2rayu.app/","v2rayn.app/","quantumult x.app/","wireguard.app/","tailscale.app/","nordvpn.app/","expressvpn.app/","protonvpn.app/","charles.app/","proxyman.app/","fiddler.app/","fiddler everywhere.app/","uu加速器.app/","雷神加速器.app/","迅游加速器.app/","奇游加速器.app/","biubiu加速器.app/","exitlag.app/","mihomo party.app/","flclash.app/","hiddify.app/","cloudflare warp.app/","zerotier one.app/","cisco secure client.app/","cisco anyconnect secure mobility client.app/","globalprotect.app/","forticlient.app/","easyconnect.app/","atrust.app/"]
        for line in processes.components(separatedBy:.newlines) {
            let parts=line.trimmingCharacters(in:.whitespaces).split(maxSplits:1,whereSeparator:{$0.isWhitespace})
            guard parts.count==2,let pid=Int32(parts[0]),pid != ownPID,!ownedPIDs.contains(pid) else{continue}
            let path=String(parts[1]),lower=path.lowercased(),name=URL(fileURLWithPath:path).lastPathComponent.lowercased()
            if engines.contains(name) || apps.contains(where:lower.contains) {
                // Do not collect process arguments, subscription URLs, or credentials.
                result.append("其他网络客户端进程："+URL(fileURLWithPath:path).lastPathComponent+"（PID \(pid)）")
            }
        }
        return Array(Set(result)).sorted()
    }
}

/// Shared by both local-business and website account handoff views.
enum ClaudeAccessPolicy {
    static func permits(_ status:GuardStatus,uid:UInt32,now:Date=Date())->Bool {
        guard status.owner==uid,status.phase=="protected",status.mode=="protected",status.ipv6Blocked,status.firewallLoaded,status.dnsApplied,status.networkConflicts?.isEmpty==true,
              let conflict=status.networkConflictCheckedAt,let health=status.checkedAt else{return false}
        return (-5...10).contains(now.timeIntervalSince(conflict)) && (-5...90).contains(now.timeIntervalSince(health))
    }
}

/// A name or executable path alone never establishes ownership.
enum LocalEngineOwnership {
    static func inspect(_ text:String,appPID:Int32,watcherPID:Int32?,helperPath:String,enginePath:String)->(owned:Set<Int32>,processes:String) {
        let rows=text.components(separatedBy:.newlines).compactMap { line -> (Int32,Int32,String)? in
            let fields=line.split(maxSplits:2,whereSeparator:{$0.isWhitespace})
            guard fields.count==3,let pid=Int32(fields[0]),let parent=Int32(fields[1]) else{return nil}
            return (pid,parent,String(fields[2]))
        }
        var owned=Set<Int32>()
        if let watcherPID,rows.contains(where:{$0.0==watcherPID && $0.1==appPID && $0.2==helperPath}) {
            owned=Set(rows.filter{$0.1==watcherPID && $0.2==enginePath}.map{$0.0})
        }
        return (owned,rows.map{"\($0.0) \($0.2)"}.joined(separator:"\n"))
    }
}
