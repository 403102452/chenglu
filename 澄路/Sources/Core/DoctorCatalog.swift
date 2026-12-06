import Foundation

struct DoctorReport:Codable,Identifiable {
    var id="CK-"+UUID().uuidString
    var startedAt=Date()
    var completedAt:Date?
    var kind="常规检查"
    var clientVersion=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "development"
    var engineVersion=""
    var profileID:UUID?
    var guardGeneration:String?
    var items=[Diagnostic]()
    var networkItems:[Diagnostic] {DoctorCatalog.networkItems(items)}
    var passed:Int {networkItems.filter{$0.verdict == .pass}.count}
    var unknown:Int {networkItems.filter{$0.verdict == .unknown}.count}
    var informational:Int {networkItems.filter{$0.verdict == .info}.count}
    var problems:Int {networkItems.filter{$0.verdict == .fail || $0.verdict == .warning}.count}
}
enum DoctorCatalog {
    static let businessIDs:Set<String>=["E9","S1","S2","S5","S6"]
    static func networkItems(_ items:[Diagnostic])->[Diagnostic] {items.filter{!businessIDs.contains($0.id)}}
    static let ordinary:[(String,String,String,String)]=[
        ("E1","系统版本","环境","读取系统版本/架构并与支持矩阵比较"),
        ("E2","防护程序权限","环境","验证运行中服务实际euid与安装文件权限，不以授权弹窗出现作成功"),
        ("E3","系统时间","环境","可信时间测量与本机偏差；缺时间源标未知"),
        ("E4","其他网络软件","环境","列出真实冲突进程和网络扩展，不能只检查系统代理"),
        ("E5","系统防火墙可用","环境","核对PF设备、规则语法与调用权限，不能只检测pfctl文件存在"),
        ("E6","系统网络扩展清单","环境","检查已识别网络过滤扩展，未知扩展标范围限制"),
        ("E7","能建立独享线路","环境","真实TCP/UDP线路握手/健康探测，不能使用配置存在代替"),
        ("E8","磁盘空间","环境","读取实际可用磁盘空间"),
        ("E10","后台运行权限","环境","launchd服务状态、配置及系统后台权限"),
        ("P1","防护规则","防护","核对挂载中的规则内容、版本、摘要与引用关系"),
        ("P2","系统防火墙已开启","防护","核对PF实际启用状态和本应用持有引用，不与应用层防火墙混同"),
        ("P3","防护组件","防护","核对内核进程、版本、控制API身份及服务进程归属"),
        ("P4","独享线路已接入","防护","核对TUN接口、地址与本应用进程关联"),
        ("P5","公网流量路由（抽检）","防护","查询三个公网地址的实际路由接口，与本实例 TUN 比对；不代表所有应用流量"),
        ("P6","系统 DNS 配置","防护","系统DNS配置、受控解析实际请求及目标路径证据"),
        ("P7","浏览器额外限制设置（可选）","防护","读取 Chrome、Edge、Brave、Firefox 的强制策略；其他浏览器的实际行为需单独检测"),
        ("P8","暂停状态","防护","后台暂停状态、截止时间、选择性保护规则一致"),
        ("L1","出口 IP","真实 IP 检查","经代理获取出口IP，与预期出口比对；只有IP没有预期值应info/unknown"),
        ("L2","绕开独享线路的连接","真实 IP 检查","直接TCP/UDP公网绕行探针及PF阻断计数/抓包交叉证据"),
        ("L3","绕开独享线路的网址查询","真实 IP 检查","对指定外部DNS直接UDP/TCP查询确认被阻断或经受控路径"),
        ("L4","网址解析不经过国内","真实 IP 检查","需要独立递归解析器观察端点；仅本地DNS地址或地区推断不足以通过"),
        ("L5","浏览器看到的 IP","真实 IP 检查","实际目标浏览器HTTP探针，与已知代理出口比较"),
        ("L6","浏览器绕开独享线路","真实 IP 检查","实际浏览器WebRTC/STUN与旁路观察结果；无候选并非自动通过"),
        ("L7","另一种网络地址","真实 IP 检查","系统层IPv6外发尝试及物理接口观察；仅ipv6:false不能通过"),
        ("L8","绕开独享线路的软件","真实 IP 检查","选择不遵循系统代理的测试进程/套接字验证路径与阻断"),
        ("L9","1 分钟网络观察","真实 IP 检查","真实一分钟观察窗口，记录接口、采样范围、丢包及不可观察项"),
        ("C1","时区","一致性","当前系统时区与可信出口时区及夏令时比较；缺地理数据未知"),
        ("S3","线路质量","网络质量","实际探测成功/失败样本统计且样本数量可见"),
        ("S4","线路速度","网络质量","限定传输量测速结果、耗时、字节、日期；未测速不显示通过"),
    ]
    static func initial()->[Diagnostic] {ordinary.map{Diagnostic(id:$0.0,title:$0.1,verdict:.unknown,detail:"尚未取得该项的有效测量证据。",group:$0.2,method:$0.3,limitations:"没有测量结果不代表正常。")}}
}
