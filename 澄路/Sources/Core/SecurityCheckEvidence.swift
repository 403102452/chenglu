import Foundation
import Darwin

enum SecurityCheckEvidence {
    static func globalIPv6(_ text:String)->Bool {
        var address=in6_addr()
        guard text.withCString({inet_pton(AF_INET6,$0,&address)})==1 else{return false}
        return withUnsafeBytes(of:&address){($0[0]&0xe0)==0x20}
    }
    // pfctl -s labels: label, evaluations, packets, bytes, optional in/out counts.
    static func packets(_ text:String,label:String)->UInt64? {
        var values=[UInt64]()
        for line in text.components(separatedBy:.newlines) {
            let p=line.split(whereSeparator:{$0.isWhitespace})
            guard p.first.map(String.init)==label else{continue}
            guard p.count>=4,p.dropFirst().allSatisfy({UInt64($0) != nil}),let n=UInt64(p[2]) else{return nil}
            values.append(n)
        }
        guard !values.isEmpty else{return nil}
        var total:UInt64=0
        for n in values{let v=total.addingReportingOverflow(n);guard !v.overflow else{return nil};total=v.partialValue}
        return total
    }
    static func delta(_ before:UInt64?,_ after:UInt64?)->UInt64? {
        guard let before,let after,after>=before else{return nil};return after-before
    }
    static func routeInterface(_ text:String)->String? {
        let values=text.components(separatedBy:.newlines).compactMap{line->String? in
            let fields=line.split(separator:":",maxSplits:1).map{String($0).trimmingCharacters(in:.whitespaces)}
            return fields.count==2 && fields[0]=="interface" ? fields[1]:nil
        }
        guard values.count==1,values[0].range(of:#"^[a-z]+[0-9]+$"#,options:.regularExpression) != nil else{return nil};return values[0]
    }
    static func direct(id:String,title:String,keys:[String],probes:[String:[String:Any]],unchanged:Bool,rulesVerified:Bool,ipv6Available:Bool?)->Diagnostic {
        let success=keys.contains{probes[$0]?["succeeded"] as? Bool==true}
        let complete=keys.allSatisfy{probes[$0]?["completed"] as? Bool==true}
        let confirmed=complete && keys.allSatisfy{probes[$0]?["baselineSucceeded"] as? Bool==true && ((probes[$0]?["blockedPackets"] as? NSNumber)?.uint64Value ?? 0) > 0}
        let absent=id=="L7" && ipv6Available==false
        let verdict:Diagnostic.Verdict = !unchanged ? .unknown : success ? .fail : absent ? .info : rulesVerified && confirmed ? .pass : .unknown
        return Diagnostic(id:id,title:title,verdict:verdict,detail:!unchanged ? "检查期间连接发生变化，本次结果无效，请重新检查。" : success ? "绑定物理接口的外连请求成功，发现绕行，需要修复防护。" : absent ? "物理网卡没有全球 IPv6 地址，本环境不适用 IPv6 直连测试；没有把缺少 IPv6 当作阻断通过。" : verdict == .pass ? "受保护路径的对照请求成功，物理接口直连未建立；检测期间对应阻断规则有命中，规则摘要前后保持一致。" : complete ? "直连未建立，但未同时取得可用对照、规则一致性和阻断计数，无法确认失败原因。检查已结束，详见证据。" : "探针未执行完整，请检查防护后台后重试。",group:"深度检查",method:"同目标对照请求＋物理接口探针＋PF 阻断计数与规则摘要",evidence:keys.map{"\($0)：对照=\(probes[$0]?["baselineSucceeded"] ?? false)，阻断计数增量=\(probes[$0]?["blockedPackets"] ?? "未取得")"},limitations:"结论只覆盖本次探针与已核对规则；计数是该阻断规则的总命中，不作逐包归因，也不证明所有程序永不绕行。",execution:!unchanged || !complete && !absent ? .blocked : absent ? .unavailable : verdict == .unknown ? .inconclusive : .measured)
    }
}
