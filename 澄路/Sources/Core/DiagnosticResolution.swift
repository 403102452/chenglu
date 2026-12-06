import Foundation

enum DiagnosticResolution {
    static func isLimitation(_ item:Diagnostic)->Bool {
        item.verdict != .fail && (item.execution == .unavailable || item.execution == .inconclusive)
    }
    static func needsUserAction(_ item:Diagnostic)->Bool {needsAction(item) && !isLimitation(item)}
    static func needsAction(_ item:Diagnostic)->Bool {
        item.verdict == .fail || item.verdict == .warning || item.verdict == .unknown
    }
    /// Only combine completed reports from this run and this connection. A
    /// browser IPv6 result never overwrites an independent physical probe.
    static func combined(_ reports:[DoctorReport],since:Date,profileID:UUID?,generation:String?,stageFailures:[String:String]=[:])->DoctorReport? {
        guard let profileID,let generation,!generation.isEmpty else{return nil}
        let current=reports.filter{$0.startedAt>=since && $0.completedAt != nil && $0.profileID==profileID && $0.guardGeneration==generation}
        guard let basic=current.first(where:{$0.kind=="常规检查" || $0.kind=="后台自动检查"}) else{return nil}
        var result=basic;result.id="CK-"+UUID().uuidString;result.kind="处理与复检汇总";result.startedAt=since
        result.items=basic.networkItems
        for kind in ["独立浏览器实测","一分钟深度检查"] {
            guard let report=current.first(where:{$0.kind==kind}) else{
                if let reason=stageFailures[kind] {
                    let ids=kind=="独立浏览器实测" ? ["L5","L6"] : ["L2","L3","L9"]
                    for index in result.items.indices where ids.contains(result.items[index].id) {
                        result.items[index].verdict = .unknown;result.items[index].execution = .blocked
                        result.items[index].detail=kind+"未完成："+reason
                    }
                }
                continue
            }
            result=applying(report,to:result)

        }
        result.completedAt=Date();return result
    }
    static func applying(_ supplement:DoctorReport,to base:DoctorReport)->DoctorReport {
        var result=base
        for original in supplement.networkItems {
            var row=original
            if row.id=="L7",supplement.kind=="一分钟深度检查" {
                row=Diagnostic(id:"deep-ipv6",title:row.title,verdict:row.verdict,detail:row.detail,group:row.group,method:row.method,evidence:row.evidence,limitations:row.limitations,measuredAt:row.measuredAt,execution:row.execution)
            }
            if let index=result.items.firstIndex(where:{$0.id==row.id}){result.items[index]=row}else{result.items.append(row)}
        }
        if supplement.kind=="独立浏览器实测",let failure=supplement.items.first(where:{$0.id=="L10" && $0.execution == .blocked}) {
            for index in result.items.indices where ["L5","L6","L7","browser-ipv6-policy","P7"].contains(result.items[index].id) {
                result.items[index].verdict = .unknown;result.items[index].execution = .blocked;result.items[index].detail=failure.detail
            }
        }
        if supplement.kind=="一分钟深度检查",let failure=supplement.items.first(where:{$0.id=="L9" && $0.execution == .blocked}) {
            for index in result.items.indices where ["L2","L3","deep-ipv6"].contains(result.items[index].id) {
                result.items[index].verdict = .unknown;result.items[index].execution = .blocked;result.items[index].detail=failure.detail
            }
        }
        return result
    }
    /// Basic checks reuse only recent same-session evidence, labelled by its own timestamp.
    static func preservingRecentEvidence(_ report:DoctorReport,history:[DoctorReport],now:Date=Date())->DoctorReport {
        guard let profile=report.profileID,let generation=report.guardGeneration else{return report}
        var result=report
        for kind in ["独立浏览器实测","一分钟深度检查"] {
            if let previous=history.filter({$0.kind==kind && $0.profileID==profile && $0.guardGeneration==generation && $0.completedAt != nil && (0...900).contains(now.timeIntervalSince($0.startedAt))}).max(by:{$0.startedAt<$1.startedAt}) {
                result=applying(previous,to:result)
                for index in result.items.indices where previous.items.contains(where:{$0.id==result.items[index].id}) {
                    result.items[index].evidence.append("引用同一连接的实测："+previous.startedAt.formatted())
                }
            }
        }
        return result
    }
    static func ruleEvidence(readable:Bool,connected:Bool,anchor:Bool?,ipv6:Bool?,failClosed:Bool?,ruleSetMatches:Bool?=nil)->Diagnostic {
        let flags=[anchor,ipv6,failClosed],complete=flags.allSatisfy{$0==true}
        let failure=readable && connected && (flags.contains{$0==false} || ruleSetMatches==false)
        let verified=readable && connected && complete && ruleSetMatches==true
        let execution:Diagnostic.Execution = !connected ? .requiresConnection : !readable || flags.contains(where:{$0==nil}) ? .blocked : verified ? .measured : complete ? .inconclusive : .measured
        return Diagnostic(id:"P1",title:"当前防火墙规则一致性",verdict:verified ? .pass : failure ? .fail : .unknown,
            detail:verified ? "当前规则摘要与安装记录一致，PF 已启用；规则入口、IPv6 阻断和失效阻断均存在。" : !connected ? "尚未建立完整防护，请连接后检查规则。" : !readable ? "无法读取当前防火墙规则，请检查后台权限后重试。" : failure ? "当前规则与安装记录不一致，或缺少必要的阻断规则，需要重建防护并复检。" : complete ? "规则入口、IPv6 阻断和失效阻断均已读到；规则全文一致性与实际执行路径仍缺完整交叉证据。" : "规则读回信息不完整，请重新检查。",
            group:"防护",method:"后台核对 PF 启用状态、启动会话、规则摘要及规则入口",evidence:["入口=\(anchor.map(String.init) ?? "unknown")","IPv6规则=\(ipv6.map(String.init) ?? "unknown")","失效阻断=\(failClosed.map(String.init) ?? "unknown")"],limitations:"规则一致性核对不代替实际外连探针验证。",execution:execution)
    }
    static func headline(_ report:DoctorReport)->String {
        guard report.completedAt != nil else{return "检查尚未结束"}
        let failed=report.networkItems.filter{$0.verdict == .fail}.count
        let actions=report.networkItems.filter(needsUserAction).count
        if failed>0{return "检查完成 · 发现 \(failed) 项异常"}
        if actions>0{return "检查完成 · \(actions) 项需要处理"}
        if report.passed==0{return "检查完成 · 尚无通过项目，请查看分项原因"}
        return report.networkItems.contains(where:isLimitation) ? "检查完成 · 已测项目无异常，部分范围未验证":"检查完成 · 已测项目无异常"
    }
    static func summary(_ report:DoctorReport)->String {
        "复检结束：\(report.passed) 项通过，\(report.networkItems.filter(needsUserAction).count) 项待处理，\(report.networkItems.filter(isLimitation).count) 项证据不足或缺少检测条件。具体原因及操作见下方；证据不足不计为通过。"
    }
}
