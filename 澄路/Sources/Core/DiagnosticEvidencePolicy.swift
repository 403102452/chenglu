import Foundation

/// Evidence categories are independent: transport reachability is neither a
/// packet-path leak proof, an IP reputation verdict nor an account-state signal.
enum DiagnosticEvidencePolicy {
    static func timezone(_ matches:Bool?)->Diagnostic.Verdict {matches == nil ? .unknown : .info}
    static func observation(contextUnchanged:Bool,captureStarted:Bool,seconds:Double,dropped:Int)->Diagnostic.Verdict {
        contextUnchanged && captureStarted && seconds.isFinite && seconds>=60 && dropped==0 ? .info : .unknown
    }
    static func directProbe(contextUnchanged:Bool,succeeded:Bool)->Diagnostic.Verdict {
        contextUnchanged && succeeded ? .fail : .unknown
    }
    static let scopeNotes=[
        "连接路径：入口、备用入口与最终出口分别核验；登记出口不等于实测出口。自营网络页显示近期分段证据。",
        "防泄漏：规则读回、物理接口观察和受控服务端记录需要交叉验证。无响应或观察窗口完整，均不能单独判定无泄漏。",
        "IP 风险：IPQS 阈值是澄路的产品策略，不是 Claude 平台规则。免费 ASN＋名单筛查不代表住宅认证，也不保证不封号。",
        "目标响应：HTTP 状态仅表示本次请求结果，403/429 不直接等于封号，成功响应也不证明账号已登录。",
        "账号状态：分配与有效期见“我的账号”；Claude 实际登录和账号状态以官方页面为准，不能由网络检测推定。"
    ]
}
