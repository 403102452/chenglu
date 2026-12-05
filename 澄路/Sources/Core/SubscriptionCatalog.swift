import Foundation

/// A credential-free inventory. Admission is separate from successful parsing.
struct SubscriptionLine:Identifiable {
    let id:String
    let identity:String
    let name:String
    let protocolName:String
    let exclusion:String?
}
enum SubscriptionCatalog {
    static func metadata(_ name:String)->Bool {
        let patterns=[#"^剩余流量\s*[:：]\s*\d+(\.\d+)?\s*[KMGT]?B$"#,#"^套餐到期\s*[:：]\s*(长期有效|永久|\d{4}[-/]\d{1,2}[-/]\d{1,2}.*)$"#,#"^过滤掉\s*\d+\s*条线路$"#]
        let name=name.trimmingCharacters(in:.whitespacesAndNewlines)
        return patterns.contains{name.range(of:$0,options:[.regularExpression,.caseInsensitive]) != nil}
    }
    static func make(_ nodes:[[String:Any]])throws->[SubscriptionLine] {
        var seen=Set<String>()
        return try nodes.enumerated().map{index,node in
            let identity=try NodeScreeningPolicy.identity(node),name=String((node["name"] as? String ?? "未命名线路").prefix(100))
            var exclusion:String?
            if metadata(name){exclusion="订阅信息占位条目，不作为连接线路。"}
            else if !seen.insert(identity).inserted{exclusion="重复节点，连接池仅保留一份。"}
            else {do{_ = try NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":[node]]))}catch{exclusion=(error as? ChengluError)?.localizedDescription ?? "协议或参数不受支持。"}}
            return SubscriptionLine(id:identity+"-\(index)",identity:identity,name:name,protocolName:String((node["type"] as? String ?? "未知").prefix(40)),exclusion:exclusion)
        }
    }
}
