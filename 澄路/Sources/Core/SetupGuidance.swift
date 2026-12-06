import Foundation

enum SetupDestination:String {case authorization,configuration,connection,checks,browser,time,backend,accounts,network,protection,lines,help}
enum SetupAction:String {case check,connect,conflicts,browserTest,browserRepair,browserSettings,browserInstall,diagnosticRepair,timeSettings,backend,configuration,lines,protection,authorization,help}
struct SetupGuidance {
    let action:SetupAction
    let title:String
    let detail:String
    static func preparation(_ id:String,managed:Bool)->SetupDestination {
        switch id {
        case "license":return .authorization
        case "exit":return managed ? .network : .configuration
        case "account":return .accounts
        case "connection":return .connection
        case "check":return .checks
        case "browser":return .browser
        case "timezone":return .time
        default:return .help
        }
    }
    static func diagnostic(_ id:String)->SetupGuidance {
        switch id {
        case "E2","E5","E10":return .init(action:.backend,title:"配置后台权限",detail:"打开后台设置，安装或更新防护组件；macOS 弹出授权时确认，然后重新检查。")
        case "E3","C1":return .init(action:.timeSettings,title:"查看时间设置",detail:"直接打开时间设置模块。连接后自动同步出口时区，可手动修改或恢复；校准系统时间需确认。")
        case "E4","conflicts":return .init(action:.conflicts,title:"检测并处理冲突",detail:"重新核对代理和内核归属；如确有其他客户端，列出应用并由你确认退出。")
        case "P7":return .init(action:.browserInstall,title:"安装浏览器保护",detail:"点击后核对当前浏览器策略；缺少策略时准备安装文件，并在本页显示安装、重启和继续复测步骤。Safari 等不支持此策略的浏览器需单独实测。")
        case "L6","L7","browser-ipv6-policy":return .init(action:.browserRepair,title:"修复防护并复测",detail:"启用完整防护后重新实测浏览器；必要时打开浏览器保护策略安装入口。")
        case "L5","L10","leak","browser-ipv4","browser-ipv6","browser-webrtc":return .init(action:.browserTest,title:"一键浏览器实测",detail:"自动打开默认浏览器的本机检测页。若发现 WebRTC 绕行，可在浏览器保护模块准备限制策略。")
        case "scope","P1","P2","P4","P5","P6","P8","L2","L3","L9","deep-ipv6":return .init(action:.diagnosticRepair,title:"处理防护并复检",detail:"检查完整防护状态，必要时重连当前线路，再执行常规、浏览器及一分钟深度检查，汇总仍需处理的项目。")
        case "L8":return .init(action:.help,title:"查看验证步骤",detail:"当前版本不能逐个验证所有软件。可先运行深度检查验证测试进程；若需核实某个应用，导出报告并提供应用名，由技术支持做独立路径观察。")
        case "S1":return .init(action:.authorization,title:"查看客户端授权",detail:"查看激活状态。自带订阅只需客户端授权，无需先购买托管线路或绑定第三方账号。")
        case "S6","E9":return .init(action:.backend,title:"检查业务后台",detail:"打开后台模块，可启动服务并重试。账号登录、授权服务和代理线路分别核验。")
        case "S2","S3","config":return .init(action:.configuration,title:"查看订阅与节点",detail:"打开配置页，查看每条线路的解析、连通性及站点响应原因；不会自动改选线路。")
        case "S4":return .init(action:.lines,title:"前往线路测速",detail:"在当前固定线路上测试上传和下载；只有你主动选择才会切换线路。")
        case "engine","api","proxy","egress","E7","P3","L1":return .init(action:.connect,title:"检查连接配置",detail:"尚未连接时一键连接固定线路并配置代理；已有连接时重新检查，避免为修复而自动换线。")
        case "E1":return .init(action:.help,title:"查看系统要求",detail:"客户端需要 macOS 14 或以上。若版本过旧，请先保存工作，再在系统设置检查系统更新；不会自动升级电脑。")
        case "E6":return .init(action:.help,title:"查看过滤软件说明",detail:"检测到的安全软件或网络过滤器不一定冲突。查看本项证据和对应软件状态；只有实测冲突时才确认退出，不自动关闭安全软件。")
        case "E8":return .init(action:.help,title:"查看空间处理步骤",detail:"打开系统设置中的存储空间查看可用容量。先关闭不需要的程序或自行移走大文件，再重新检查；澄路不会自动删除文件。")
        case "L4":return .init(action:.help,title:"查看测量条件",detail:"此项需要独立的 DNS 观察服务。未取得外部证据时无法自动判定；这不是必须由用户填写的配置，也不阻止自带订阅访问网站。")
        case "S5":return .init(action:.protection,title:"查看管理通道条件",detail:"专用管理通道属于全机防护的核查范围；建立完整防护后重试，不需要手动添加公网直连例外。")
        default:return .init(action:.check,title:"重新检查",detail:"重新执行当前模式可完成的检查；缺少测量条件时会保留原因，不会直接标成通过。")
        }
    }

    static func diagnostic(_ item:Diagnostic)->SetupGuidance {
        if item.execution == .blocked && ["L5","L6","L10"].contains(item.id) {
            return .init(action:.browserTest,title:"重新实测浏览器",detail:"本次浏览器测试未完成。保持检测页开启并允许脚本运行，点击后自动检测并回传；若仍失败，使用“指定浏览器”换一个已安装的浏览器。")
        }
        if item.execution == .inconclusive {
            switch item.id {
            case "L6":return .init(action:.browserRepair,title:"核对浏览器保护",detail:"已完成采集但没有足够的公网反射候选。若限制策略已生效，可能正是限制 UDP 导致；无需反复点击修复。可核对保护策略；需要独立结论时，由技术支持使用已知可达的 STUN 服务补测。")
            case "L7","deep-ipv6","L2","L3":return .init(action:.help,title:"查看补测条件",detail:"本次未取得外连成功证据，不能据此保证阻断有效。需要检测目标可达的基线及独立服务端记录；IPv6 还需要可用的 IPv6 网络。本项不是等待你填写设置；不要为验证而关闭防护，可导出报告交技术支持补测。")
            case "P6":return .init(action:.help,title:"查看 DNS 验证条件",detail:"本机 DNS 设置已完成，缺少独立 DNS 请求观察记录。无需反复改设置；可导出报告交技术支持补测。")
            default:return .init(action:.help,title:"查看证据范围",detail:"本次可执行的检查已结束，但当前版本不足以证明本项全部范围。无需反复点击修复；具体方法与证据可在本项展开，可导出报告交技术支持核验。")
            }
        }
        if item.execution == .blocked {return .init(action:.diagnosticRepair,title:"重试检查并汇总",detail:"本项执行受阻，具体原因见上方。点击后重新检查防护并复检；若仍失败，按新报告提示完成授权或处理冲突。")}
        if item.execution == .requiresConnection {return .init(action:.diagnosticRepair,title:"连接并复检",detail:"使用当前所选线路建立完整防护，再自动完成可执行的检查。需要授权或存在冲突时会显示处理入口。")}
        switch item.id {
        case "P1":return .init(action:.diagnosticRepair,title:"自动修复并复测",detail:"核对当前规则；发现规则不一致时，自动重建当前线路防护，再核对摘要并实测。修复仍失败时显示具体原因。")
        case "P5":return .init(action:.diagnosticRepair,title:"修复路由并复测",detail:"自动检查当前线路路由；发现已确认的防护异常时重建当前线路并复测，不切换其他节点。")
        case "P6" where item.verdict == .warning && item.detail.contains("本机防护解析器"):
            return .init(action:.help,title:"查看 DNS 验证条件",detail:"本机 DNS 已指向防护解析器；还缺独立 DNS 观察服务的实际请求记录。当前版本不能自动完成外部验证，此项无需你反复改设置；可导出报告交技术支持补测。")
        case let id where ["L2","L3","L7","deep-ipv6"].contains(id) && item.verdict == .unknown && item.execution == .measured:
            return .init(action:.help,title:"查看补测步骤",detail:"本次探针未证实绕行，也不足以证明阻断有效。需要检测目标可达的基线及独立服务端记录；IPv6 还需要可用的 IPv6 网络。导出报告交技术支持补测；更换环境后可重新运行实测。")
        default:return diagnostic(item.id)
        }
    }
}
