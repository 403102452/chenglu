import Foundation
import CryptoKit

enum ScreeningTarget:String,Codable,CaseIterable,Identifiable {
    case claude,chatgpt,youtube // youtube remains decodable only for historical reports.
    static let supported:[ScreeningTarget] = [.claude,.chatgpt]
    var id:String{rawValue}
    var title:String{switch self{case .claude:return "Claude";case .chatgpt:return "ChatGPT";case .youtube:return "YouTube"}}
    var url:String{switch self{case .claude:return "https://claude.ai/login";case .chatgpt:return "https://chatgpt.com/";case .youtube:return "https://www.youtube.com/"}}
}
struct NodeScreeningResult:Codable,Identifiable {
    enum Verdict:String,Codable {case passed,excluded,unknown}
    let id:String
    let name:String
    let verdict:Verdict
    let reason:String
    let ipv4:String?
    let country:String?
    let latencies:[Double]
    let httpStatus:Int?
    var title:String{switch verdict{case .passed:return "基础检测通过";case .excluded:return "已隔离";case .unknown:return "待复检"}}
    var transportAvailable:Bool{ipv4.map(NodeScreeningPolicy.publicIPv4)==true && latencies.count==3 && latencies.allSatisfy{$0.isFinite && $0>=0 && $0<=12} && verdict != .excluded}
    var siteNeedsBrowser:Bool{httpStatus==403 && transportAvailable}
    // Customer-facing line health is independent of site access and signed
    // reputation admission. Keep verdict unchanged for strict connection gates.
    var lineVerdict:Verdict{transportAvailable ? .passed : verdict == .excluded ? .excluded : .unknown}
    var lineDetail:String{transportAvailable ? "线路体检通过：三次公网请求成功，出口 IPv4 一致。" : reason}
    var siteDetail:String {
        guard let code=httpStatus else{return "网站响应未取得结果，不影响已完成的线路连通检测。"}
        switch code {
        case 200...299:return "网站已响应（HTTP \(code)）；账号登录状态另行确认。"
        case 403:return "网站拒绝自动请求或要求浏览器验证（HTTP 403），不代表线路不可用。"
        case 401:return "网站要求登录（HTTP 401），不代表线路不可用。"
        case 429:return "网站暂时限流（HTTP 429），请稍后访问。"
        default:return "网站返回 HTTP \(code)，仅代表本次网站响应；线路体检单独判定。"
        }
    }
}
struct NodeScreeningReport:Codable,Identifiable {
    var id=UUID()
    var schema=1
    let profileID:UUID
    let sourceDigest:String
    let target:ScreeningTarget
    let measuredAt:Date
    let results:[NodeScreeningResult]
    var reputation:[String:SignedEnvelope]?=nil
    var exits:[String]{Array(Set(results.filter{$0.verdict == .passed}.compactMap(\.ipv4))).sorted()}
    func current(source:Data,profileID:UUID,now:Date=Date())->Bool {
        let age=now.timeIntervalSince(measuredAt)
        return schema==1 && self.profileID==profileID && sourceDigest==NodeScreeningPolicy.digest(source) && age>=0 && age<=ReputationRenewalPolicy.lifetime
    }
}
enum NodeScreeningPolicy {
    static func digest(_ data:Data)->String{SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
    static func identity(_ node:[String:Any])throws->String{let normalized=(try? NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":[node]])))?.first ?? node;return digest(try JSONSerialization.data(withJSONObject:normalized,options:[.sortedKeys,.withoutEscapingSlashes]))}
    static func rawNodes(_ data:Data)throws->[[String:Any]] {
        guard data.count<=ProfileImporter.maximumBytes,let object=try JSONSerialization.jsonObject(with:data) as? [String:Any],let nodes=object["proxies"] as? [[String:Any]],!nodes.isEmpty,nodes.count<=256 else{throw ChengluError.message("筛选需要1–256条实际节点。")}
        return nodes
    }
    static func publicIPv4(_ value:String)->Bool {
        guard IPv4.isAddress(value) else{return false}
        let a=value.split(separator:".").compactMap{Int($0)}
        return a[0]>0 && a[0]<224 && a[0] != 10 && a[0] != 127 && !(a[0]==100 && (64...127).contains(a[1])) && !(a[0]==169 && a[1]==254) && !(a[0]==172 && (16...31).contains(a[1])) && !(a[0]==192 && [0,168].contains(a[1])) && !(a[0]==198 && [18,19].contains(a[1])) && !(a[0]==198 && a[1]==51 && a[2]==100) && !(a[0]==203 && a[1]==0 && a[2]==113)
    }
    static func evaluate(id:String,name:String,addresses:[String],country:String?,latencies:[Double],targetStatus:Int?,challenge:Bool)->NodeScreeningResult {
        func result(_ verdict:NodeScreeningResult.Verdict,_ reason:String)->NodeScreeningResult {NodeScreeningResult(id:id,name:name,verdict:verdict,reason:reason,ipv4:addresses.first(where:publicIPv4),country:country,latencies:latencies,httpStatus:targetStatus)}
        guard addresses.count==3,latencies.count==3,latencies.allSatisfy({$0.isFinite && $0>=0 && $0<=12}) else{return result(.unknown,"出口探测未全部完成，不能判定节点不可用或IP信誉。")}
        guard addresses.allSatisfy(publicIPv4) else{return result(.excluded,"探测未得到有效公网IPv4出口。")}
        guard Set(addresses).count==1 else{return result(.excluded,"本次多次请求观测到不同出口，不纳入固定IP线路池。")}
        if challenge || targetStatus==403 {return result(.unknown,"目标入口拒绝请求或要求浏览器验证，暂不纳入；这不证明账号被封或IP不纯净。")}
        if targetStatus==429 {return result(.unknown,"目标入口返回限流（HTTP 429）；稍后复检，不自动轮换出口或反复重试。这不证明IP信誉差或账号被封。")}
        if let status=targetStatus,(500...599).contains(status) {return result(.unknown,"目标入口或中间代理返回HTTP \(status)；请核对目标站点服务状态后复检。出口探测已成功，不能据此判定整条线路断网或账号被封。")}
        if targetStatus==401 {return result(.unknown,"目标入口要求身份验证（HTTP 401）；未登录探针无法确认账号状态，不判为脏IP或封号。")}
        guard let status=targetStatus,(200...299).contains(status) else{return result(.unknown,"目标入口可用性未确认（重定向、限流或请求失败），等待复检。")}
        return result(.passed,"三次IPv4出口一致、HTTPS入口可达；IP信誉、登录和账号安全未验证。")
    }
    static func filtered(_ nodes:[[String:Any]],report:NodeScreeningReport,source:Data,profileID:UUID,exit:String,now:Date=Date())throws->Data {
        guard report.current(source:source,profileID:profileID,now:now),publicIPv4(exit),report.exits.contains(exit) else{throw ChengluError.message("筛选报告缺失、已过期或订阅改变，请重新检测并选择出口。")}
        let allowed=Set(report.results.filter{$0.verdict == .passed && $0.ipv4==exit}.map(\.id))
        var selected=[[String:Any]](),seen=Set<String>(),names=Set<String>()
        for var node in nodes {
            guard !SubscriptionCatalog.metadata(node["name"] as? String ?? "") else{continue}
            let id=try identity(node);guard allowed.contains(id),seen.insert(id).inserted else{continue}
            let base=node["name"] as? String ?? "线路";var name=base,index=2
            while names.contains(name){name=String(base.prefix(80))+" (\(index))";index+=1}
            names.insert(name);node["name"]=name;selected.append(node)
        }
        guard !selected.isEmpty else{throw ChengluError.message("没有本次检查通过的线路，保持未连接。")}
        return try JSONSerialization.data(withJSONObject:["proxies":NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":selected]))],options:[.sortedKeys,.withoutEscapingSlashes])
    }
}
