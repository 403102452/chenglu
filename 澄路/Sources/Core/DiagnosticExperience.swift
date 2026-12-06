import Foundation

enum DiagnosticExperience:String,CaseIterable {
    case basic,deep,browser,line
    var title:String {switch self{case .basic:return "网络基础检查";case .deep:return "一分钟深度检查";case .browser:return "浏览器隐私检查";case .line:return "线路体检"}}
    var location:String {switch self{case .basic:return "客户端内检查";case .deep:return "客户端内观察 · 60 秒";case .browser:return "打开浏览器检测页";case .line:return "独立线路体检窗口"}}
    var scope:String {switch self{
    case .basic:return "核对防火墙、代理冲突、路由、DNS 和防护组件；在本页查看设置检查结果。"
    case .deep:return "在当前防护下测试物理网卡的 IPv4、DNS 和 IPv6 绕行；在本页显示倒计时及探针结果。"
    case .browser:return "由你选择的浏览器检测 IPv4、IPv6 和 WebRTC，网页显示采集结果并回传本页。"
    case .line:return "逐条检测节点连通性和出口一致性；结果留在线路体检窗口，网站访问另列。"
    }}
    static func reportTitle(_ kind:String)->String {switch kind{
    case "常规检查","后台自动检查":return "网络基础检查报告"
    case "独立浏览器实测":return "浏览器隐私检查报告"
    case "一分钟深度检查":return "一分钟深度检查报告"
    case "处理与复检汇总":return "一键修复与复检汇总"
    default:return kind
    }}
}
