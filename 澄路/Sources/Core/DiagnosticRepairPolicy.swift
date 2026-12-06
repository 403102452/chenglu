import Foundation

enum DiagnosticRepairPolicy {
    // Only observed failures in settings owned by Chenglu justify rebuilding.
    // Missing evidence, optional enhancements, site challenges and IP reputation
    // cannot trigger reconnects or change the selected subscription/line.
    static let networkIDs:Set<String>=["P1","P2","P3","P4","P5","P6","P8","L2","L3","L7","deep-ipv6","browser-ipv6-policy"]
    static func networkFailures(_ items:[Diagnostic])->[Diagnostic] {
        items.filter{networkIDs.contains($0.id) && $0.verdict == .fail}
    }
    static func needsBrowserRepair(_ items:[Diagnostic])->Bool {
        items.contains{$0.id=="L6" && $0.verdict == .fail}
    }
    static func repaired(_ originals:[Diagnostic],after:[Diagnostic])->[String] {
        var seen=Set<String>()
        return originals.filter{row in seen.insert(row.id).inserted && after.contains{$0.id==row.id && $0.verdict == .pass}}.map(\.title)
    }
    static func lineSummary(_ items:[Diagnostic])->String {
        if items.contains(where:{$0.id=="L1" && $0.verdict == .pass}) {
            return "当前线路：出口连通检查通过。下方系统与浏览器设置的处理结果不代表 IP 信誉不合格。"
        }
        if items.contains(where:{$0.id=="E7" && $0.verdict == .pass}) {
            return "当前线路：已取得连通证据；固定出口一致性另行核对。防护设置与 IP 信誉分别判断。"
        }
        return "线路可用性、系统防护和网站验证分别判断；未完成的防护检查不代表节点不纯净。"
    }
}
