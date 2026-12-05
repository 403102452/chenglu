import Foundation

enum DoctorExecutionPolicy {
    static func permitsRead(peer:UInt32,owner:UInt32,console:UInt32)->Bool {
        peer==0 || (peer==console && console>0 && (owner==0 || owner==peer))
    }
    /// Every planned item must end with a real observation or an explicit reason.
    /// This never promotes an unmeasured check to pass or information.
    static func finish(_ input:[Diagnostic],connected:Bool,backendIssue:String)->[Diagnostic] {
        input.map { original in
            var row=original
            guard row.execution==nil else{return row}
            row.verdict = .unknown
            switch row.id {
            case "E3","E7","L1":
                row.execution = connected ? .blocked : .requiresConnection
                row.detail = connected ? "本次未取得有效的代理测量响应，请检查连接后重新运行常规检查。" : "当前未建立完整防护连接；连接后重跑常规检查，将通过已选出口执行本项探测。"
            case "P5","L2","L3","L7","L9":
                row.execution = .separateTest
                row.detail = "请在完整防护连接后点击“一分钟深度检查”，执行物理接口探针与抓包观察。常规检查不启动抓包。"
            case "L5","L6":
                row.execution = .separateTest
                row.detail = "请点击“默认浏览器实测”或选择指定浏览器。本项需要真实浏览器运行，常规检查无法代替。"
            case "L4":
                row.execution = .unavailable
                row.detail = "尚未配置独立递归 DNS 观察端点，无法证明解析路径的地域。本机 DNS 设置不能代替这项实测。"
            case "L8":
                row.execution = .unavailable
                row.detail = "尚未提供任意第三方软件的独立路径观察。深度检查只覆盖测试进程，不能证明所有软件均无绕行。"
            case "S4":
                row.execution = .separateTest
                row.detail = "当前没有有效测速结果。请连接后到“线路”运行下载测速；常规检查不自动消耗测速流量。"
            case "S5":
                row.execution = .unavailable
                row.detail = "尚无独立管理通道的端到端探测结果；本机业务端口可访问不能证明专用通道正常。"
            default:
                row.execution = .blocked
                row.detail = backendIssue.isEmpty ? "本项未返回测量结果，请重新运行常规检查；持续失败时请导出此报告排查。" : "本项检查受阻："+backendIssue
            }
            row.limitations = "未完成实测，不计为通过。"
            return row
        }
    }
}
