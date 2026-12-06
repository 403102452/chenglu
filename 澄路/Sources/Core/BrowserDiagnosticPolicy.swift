import Foundation

/// Keep enforcement evidence distinct from a browser request timing out.
enum BrowserDiagnosticPolicy {
    static func ipv6Blocked(_ status:GuardStatus,readable:Bool,unchanged:Bool,now:Date=Date())->Bool {
        guard readable,unchanged,status.phase=="protected",status.mode=="protected",
              status.firewallLoaded,status.ipv6Blocked,let checked=status.checkedAt else{return false}
        return (-5...90).contains(now.timeIntervalSince(checked))
    }
    static func ipv6(_ address:String,unchanged:Bool,blocked:Bool,physicalIPv6Available:Bool?=nil)->Diagnostic {
        if unchanged,address.isEmpty,physicalIPv6Available==false {
            return Diagnostic(id:"L7",title:"浏览器 IPv6 外连实测",verdict:.info,detail:"物理网卡没有全球 IPv6 地址，本环境不适用 IPv6 直连实测。系统阻断设置另行核对，无需反复运行此项。",group:"浏览器",method:"浏览器 IPv6-only 请求＋物理接口地址检查",limitations:"没有 IPv6 地址不作为阻断通过；切换到有 IPv6 的网络后应重新检查。",execution:.unavailable)
        }

        let observed=IPv6.isAddress(address)
        return Diagnostic(id:"L7",title:"浏览器 IPv6 外连实测",verdict:!unchanged ? .unknown : observed ? .fail : .unknown,
            detail:!unchanged ? "检测期间连接已变化，请重新实测。" : observed ? "浏览器仍取得 IPv6 出口，需要修复全机阻断后复测。" : blocked ? "系统已确认加载 IPv6 阻断；本次浏览器未取得 IPv6 地址。请求失败本身不能证明阻断有效。" : "尚未确认系统 IPv6 阻断，浏览器查询也未完成。请启用全机防护后复测。",
            group:"浏览器",method:"浏览器 IPv6-only 请求；系统规则单独读回",limitations:"请求失败也可能源于网络或检测服务不可用。",execution:!unchanged ? .blocked : !observed && blocked ? .inconclusive : .measured)
    }
    static func webrtc(_ candidates:[String],state:String?,expected:String,unchanged:Bool)->Diagnostic {
        let reflected=candidates.compactMap{line->String? in let p=line.split(separator:" ");guard p.count>7,p[7]=="srflx",(IPv4.isPublicAddress(String(p[4])) || IPv6.isAddress(String(p[4]))) else{return nil};return String(p[4])}
        let different=reflected.contains{$0 != expected}
        let verdict:Diagnostic.Verdict = !unchanged ? .unknown : different ? .fail : !reflected.isEmpty && state=="complete" ? .pass : .unknown
        let execution:Diagnostic.Execution = !unchanged ? .blocked : verdict != .unknown ? .measured : state=="unsupported" ? .unavailable : state=="error" ? .blocked : .inconclusive
        let detail = !unchanged ? "检查期间连接变化或缺少已知出口，请稳定连接后重新实测。" : different ? "发现与当前固定出口不同的公网反射地址，需要限制浏览器 WebRTC 并复测。" : verdict == .pass ? "本次采集的公网反射地址均与固定出口一致。仅代表本次浏览器和 STUN 测试。" : state=="unsupported" ? "此浏览器未提供 WebRTC 测试接口，无法执行该项；可选择受支持的浏览器实测。" : state=="error" ? "WebRTC 测试执行失败，请重启浏览器后重测。" : "本次未取得足够的公网反射候选，已结束采集。可能是保护策略限制了 UDP，或 STUN 服务未响应；不是仍在等待，也不能据此判定泄漏或通过。"
        return Diagnostic(id:"L6",title:"浏览器 WebRTC 出口",verdict:verdict,detail:detail,group:"浏览器",method:"WebRTC 数据通道与 STUN 公网反射候选",limitations:"无候选不代表所有 WebRTC 流量均受控；TURN 中继和局域网候选不作为公网出口判定。",execution:execution)
    }
    static func failure(startedAt:Date,profileID:UUID?,generation:String?,reason:String)->DoctorReport {
        var report=DoctorReport();report.kind="独立浏览器实测";report.startedAt=startedAt;report.completedAt=Date();report.profileID=profileID;report.guardGeneration=generation
        report.items=[Diagnostic(id:"L10",title:"浏览器检测未完成",verdict:.unknown,detail:reason,group:"浏览器",method:"一次性本机检测页回传",limitations:"本次没有有效结果，历史报告保留供查看，不作为本次成功。",execution:.blocked)]
        return report
    }
    static func latestBrowserReport(_ reports:[DoctorReport],profileID:UUID?)->DoctorReport? {
        reports.filter{$0.kind=="独立浏览器实测" && $0.profileID==profileID}.max{$0.startedAt<$1.startedAt}
    }
}
