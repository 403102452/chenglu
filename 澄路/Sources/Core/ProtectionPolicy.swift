import Foundation
import Darwin
import CoreFoundation

struct GuardEndpoint: Codable, Equatable {
    let address: String
    let port: Int
    let transport: String
    func validate() throws {
        guard IPv4.isAddress(address), (1...65535).contains(port), ["tcp","udp"].contains(transport) else { throw ChengluError.message("代理出口地址、端口或协议无效。") }
    }
}

enum IPv4 {
    static func isAddress(_ text: String) -> Bool {
        var address=in_addr(); return text.withCString { inet_pton(AF_INET,$0,&address) } == 1
    }
    static func isPublicAddress(_ text:String)->Bool {
        guard isAddress(text) else{return false};let o=text.split(separator:".").compactMap{Int($0)}
        guard o[0]>0,o[0]<224,o[0] != 10,o[0] != 127,!(o[0]==100 && (64...127).contains(o[1])),!(o[0]==169 && o[1]==254),!(o[0]==172 && (16...31).contains(o[1])),!(o[0]==192 && o[1]==168),!(o[0]==198 && (18...19).contains(o[1])) else{return false}
        return true
    }
    static func isCIDR(_ text: String) -> Bool {
        let p=text.split(separator:"/",omittingEmptySubsequences:false)
        return p.count == 2 && isAddress(String(p[0])) && Int(p[1]).map{(0...32).contains($0)} == true
    }
    static func isNarrowCIDR(_ text:String)->Bool {
        guard isCIDR(text),let bits=Int(text.split(separator:"/")[1]) else{return false}
        let octets=text.split(separator:"/")[0].split(separator:".").compactMap{Int($0)}
        return bits >= 16 && (1...223).contains(octets[0]) && octets[0] != 127 && !(octets[0] == 198 && (18...19).contains(octets[1]))
    }
    static func isPrivateCIDR(_ text:String)->Bool {
        let parts=text.split(separator:"/"); guard isCIDR(text),let bits=Int(parts[1]) else{return false}
        let octets=parts[0].split(separator:".").compactMap{Int($0)}
        return (octets[0] == 10 && bits >= 8) || (octets[0] == 172 && (16...31).contains(octets[1]) && bits >= 12) || (octets[0] == 192 && octets[1] == 168 && bits >= 16) || (octets[0] == 169 && octets[1] == 254 && bits >= 16)
    }
}

struct GuardOptions: Codable {
    var selectedLine:String?=nil
    var allowLAN = true
    var exceptions: [String] = []
    var expectedExitIPv4: String? = nil
    var reputationExpiresAt: Date? = nil
    var clientLicenseExpiresAt: Date? = nil
    var protectClaudeDuringPause = true
    var pauseUntil: Date? = nil
    var mixedPort = 18790
    var controllerPort = 19090
    var label = "我的出口"
    func validate(allowExpiredReputation:Bool=false) throws {
        guard (1024...65535).contains(mixedPort), (1024...65535).contains(controllerPort),mixedPort != controllerPort else {throw ChengluError.message("本地代理端口不正确。")}
        guard exceptions.count <= 32,exceptions.allSatisfy(IPv4.isPrivateCIDR) else {throw ChengluError.message("全局出口不允许公网直连例外；仅接受私有局域网IPv4 CIDR，每份配置最多32条。")}
        if let ip=expectedExitIPv4, !ip.isEmpty, !IPv4.isAddress(ip) {throw ChengluError.message("预期出口必须是IPv4地址。")}
        guard label.count <= 100 else {throw ChengluError.message("出口名称过长。")}
        if let expiry=clientLicenseExpiresAt{guard expiry.timeIntervalSince1970.isFinite,(allowExpiredReputation || expiry>Date()) else{throw ChengluError.message("客户端授权已过期，请联系发码方续期。")}}
        if let expiry=reputationExpiresAt{guard expiry.timeIntervalSince1970.isFinite,(allowExpiredReputation || expiry>Date()),expiry.timeIntervalSinceNow<=ReputationRenewalPolicy.lifetime+5 else{throw ChengluError.message("IP 信誉已过期或有效期无效，请重新检测。")}}
    }
}

struct GuardStatus: Codable {
    var phase = "idle"
    var detail = "尚未开启系统防护"
    var mode = "protected"
    var installed = false
    var owner: UInt32 = 0
    var since: Date? = nil
    var checkedAt: Date? = nil
    var networkConflicts:[String]?=nil
    var networkConflictCheckedAt:Date?=nil
    var pauseUntil: Date? = nil
    var tunnel: String? = nil
    var physicalInterface: String? = nil
    var firewallLoaded = false
    var ipv6Blocked = false
    var dnsApplied = false
    var endpointCount = 0
    var exitIPv4: String? = nil
    var mixedPort = 18790
    var controllerPort = 19090
    var apiSecret: String? = nil
    var label = ""
    var generation = UUID().uuidString
    var revision = 1
    var clockCalibration:ClockCalibration?=nil
    var usage:TrafficSummary?=nil
    var usageSyncFailed:Bool?=nil
    var coverageContext:ProtectionCoverageContext?=nil
}

/// Only this closed JSON schema may reach a root-owned engine. External YAML,
/// provider paths, scripts, certificates on disk and arbitrary engine fields never do.
enum NodePolicy {
    /// Older subscriptions may repeat ws-path/ws-headers beside ws-opts.
    /// Normalize only these known aliases; conflicting values remain an error.
    static func normalizeWebSocketAliases(_ input:[String:Any])throws->[String:Any] {
        guard input["ws-path"] != nil || input["ws-headers"] != nil else{return input}
        guard input["network"] as? String=="ws",["vmess","vless","trojan"].contains(input["type"] as? String ?? "") else{throw ChengluError.message("旧版 WebSocket 字段需要明确的 WS 传输节点。")}
        var item=input,options=[String:Any]()
        if let raw=input["ws-opts"]{guard let parsed=raw as? [String:Any] else{throw ChengluError.message("WebSocket选项不正确。")};options=parsed}
        if let raw=input["ws-path"] {
            guard let path=raw as? String else{throw ChengluError.message("旧版 WS 路径无效。")}
            if let existing=options["path"]{guard existing as? String==path else{throw ChengluError.message("订阅的新旧 WS 路径冲突，请更新订阅。")}}
            options["path"]=path
        }
        if let raw=input["ws-headers"] {
            guard let headers=raw as? [String:String] else{throw ChengluError.message("旧版 WS 请求头无效。")}
            if let existing=options["headers"]{guard existing as? [String:String]==headers else{throw ChengluError.message("订阅的新旧 WS 请求头冲突，请更新订阅。")}}
            options["headers"]=headers
        }
        item.removeValue(forKey:"ws-path");item.removeValue(forKey:"ws-headers");item["ws-opts"]=options
        return item
    }
    // A protected core may use only the exact port admitted by PF. Normalize
    // Hysteria port hopping to the first advertised port, never a broad range.
    static func fixedHysteriaPort(_ raw:Any)throws->Int {
        guard let text=raw as? String,!text.isEmpty,text.count<=2048 else{throw ChengluError.message("Hysteria2端口范围无效。")}
        let parts=text.split(separator:",",omittingEmptySubsequences:false)
        guard parts.count<=64 else{throw ChengluError.message("Hysteria2端口范围过多。")}
        var first:Int?
        for part in parts {
            let bounds=part.split(separator:"-",omittingEmptySubsequences:false)
            guard (1...2).contains(bounds.count),bounds.allSatisfy({$0.range(of:#"^[0-9]{1,5}$"#,options:.regularExpression) != nil}),
                  let low=Int(bounds[0]),(1...65535).contains(low),
                  let high=Int(bounds.last!),low<=high,high<=65535 else{throw ChengluError.message("Hysteria2端口范围无效。")}
            if first==nil{first=low}
        }
        return first!
    }
    static let allowedTypes: Set<String> = ["ss","vmess","vless","trojan","hysteria2","socks5","http","tuic"]
    static let strings: Set<String> = ["name","type","server","uuid","password","username","cipher","flow","servername","sni","client-fingerprint","obfs","obfs-password","congestion-controller","udp-relay-mode"]
    static let booleans: Set<String> = ["udp","tls","skip-cert-verify","disable-sni","reduce-rtt","fast-open"]
    static let numbers: Set<String> = ["port","alterId","up","down","heartbeat-interval","request-timeout"]
    static func sanitize(_ data:Data) throws -> [[String:Any]] {
        guard data.count <= 4*1024*1024, let object=try JSONSerialization.jsonObject(with:data) as? [String:Any],let input=object["proxies"] as? [[String:Any]], !input.isEmpty,input.count <= 256 else {throw ChengluError.message("防护模式需要1–256个JSON节点。")}
        var names=Set<String>();var result=[[String:Any]]()
        for original in input {
            let item=try normalizeWebSocketAliases(original)
            guard let type=item["type"] as? String,allowedTypes.contains(type),let server=item["server"] as? String,!server.isEmpty, server.count <= 253,server.range(of:#"^[A-Za-z0-9.-]+$"#,options:.regularExpression) != nil, let port=item["port"] as? Int,(1...65535).contains(port), let name=item["name"] as? String,!name.isEmpty,name.count<=100,!names.contains(name), !["DIRECT","REJECT",ConfigFactory.choice,ConfigFactory.automatic].contains(name) else {throw ChengluError.message("节点类型、IPv4/域名、端口或名称不符合防护模式要求。")}
            names.insert(name)
            let allowed=strings.union(booleans).union(numbers).union(["network","ws-opts","grpc-opts","reality-opts","alpn"]).union(type=="hysteria2" ? ["ports","hop-interval"] : [])
            guard Set(item.keys).isSubset(of:allowed) else {throw ChengluError.message("节点包含防护模式尚未支持的扩展字段；请导出标准节点或使用分享链接。")}
            var node=[String:Any]()
            for (key,value) in item {
                if strings.contains(key) {guard let v=value as? String,v.utf8.count<=8192 else{throw ChengluError.message("节点文本字段不正确。")};node[key]=v}
                else if booleans.contains(key) {guard let v=value as? NSNumber, CFGetTypeID(v) == CFBooleanGetTypeID() else{throw ChengluError.message("节点开关字段不正确。")};node[key]=v.boolValue}
                else if numbers.contains(key) {guard let v=value as? NSNumber,CFGetTypeID(v) != CFBooleanGetTypeID(),v.doubleValue.isFinite,v.doubleValue.rounded()==v.doubleValue,v.doubleValue>=0,v.doubleValue<=1_000_000 else{throw ChengluError.message("节点数值字段不正确。")};node[key]=v.intValue}
            }
            if let raw=item["network"] {guard let net=raw as? String,["tcp","ws","grpc"].contains(net) else{throw ChengluError.message("防护模式暂不支持该传输。")};node["network"]=net}
            if let alpn=item["alpn"] {guard let list=alpn as? [String],list.count<=10,list.allSatisfy({$0.count<=100}) else{throw ChengluError.message("ALPN不正确。")};node["alpn"]=list}
            if let opts=item["ws-opts"] {
                guard let o=opts as? [String:Any],Set(o.keys).isSubset(of:["path","headers","max-early-data","early-data-header-name"]) else{throw ChengluError.message("WebSocket选项不正确。")}
                var out=[String:Any]()
                for key in ["path","early-data-header-name"] {if let value=o[key] {guard let v=value as? String,v.count<=4096,v.rangeOfCharacter(from:.newlines)==nil else{throw ChengluError.message("WS文本参数无效。")};out[key]=v}}
                if let value=o["max-early-data"] {guard let n=value as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),n.doubleValue.rounded()==n.doubleValue,(0...65536).contains(n.intValue) else{throw ChengluError.message("WS早期数据参数无效。")};out["max-early-data"]=n.intValue}
                if let value=o["headers"] {guard let h=value as? [String:String],h.count<=16,h.allSatisfy({!$0.key.isEmpty && $0.key.count<=100 && $0.key.rangeOfCharacter(from:.newlines)==nil && $0.value.rangeOfCharacter(from:.newlines)==nil && $0.value.count<=4096}) else{throw ChengluError.message("WS请求头无效。")};out["headers"]=h}
                node["ws-opts"]=out
            }
            if let raw=item["grpc-opts"] {guard let o=raw as? [String:Any],Set(o.keys).isSubset(of:["grpc-service-name"]),let name=o["grpc-service-name"] as? String,name.count<=512 else{throw ChengluError.message("gRPC参数无效。")};node["grpc-opts"]=["grpc-service-name":name]}
            if let raw=item["reality-opts"] {guard let o=raw as? [String:String],Set(o.keys).isSubset(of:["public-key","short-id"]),o["public-key"]?.isEmpty==false,o.values.allSatisfy({$0.count<=256}) else{throw ChengluError.message("Reality参数无效。")};node["reality-opts"]=o}
            // Certificate validation is mandatory in the system protection profile.
            guard (node["skip-cert-verify"] as? Bool) != true else {throw ChengluError.message("系统防护模式不接受关闭TLS证书校验的节点。")}
            node["skip-cert-verify"]=false
            if type=="hysteria2",let ports=item["ports"]{node["port"]=try fixedHysteriaPort(ports)}
            result.append(node)
        }
        return result
    }
}

struct PFPolicy {
    static let anchor = "com.apple/000.chenglu"
    static let engineGID: UInt32 = 59991
    static let screeningGID: UInt32 = 59992
    static let managementGID: UInt32 = 59993
    static let claudeIPv4Ranges = ["160.79.104.0/21","34.36.57.103/32","34.120.108.227/32","35.190.46.17/32"]
    static let lan = ["10.0.0.0/8","172.16.0.0/12","192.168.0.0/16","169.254.0.0/16"]
    static func render(endpoints:[GuardEndpoint], tunnel:String?, allowLAN:Bool, exceptions:[String], paused:Bool=false, preactivation:Bool=false, bootstrap:Bool=false, captiveResolvers:[String]=[], claudeIPv4:[String]=[],screening:[GuardEndpoint]=[],managementIPv4:[String]=[]) throws -> String {
        guard (preactivation || !endpoints.isEmpty),endpoints.count<=512,exceptions.count<=32,exceptions.allSatisfy(IPv4.isPrivateCIDR) else{throw ChengluError.message("防火墙输入无效；公网不可设为直连例外。")}
        guard !bootstrap || preactivation else{throw ChengluError.message("启动解析只能用于开通前的连接过渡。")}
        if preactivation {guard endpoints.isEmpty,tunnel==nil,!paused,exceptions.isEmpty else{throw ChengluError.message("开通前仅允许局域网，不能混入出口、TUN或公共直连例外。")}}
        for item in endpoints {try item.validate()}
        guard screening.count<=512,tunnel==nil || screening.isEmpty,!paused || screening.isEmpty else{throw ChengluError.message("探测只允许在阻断保护态执行。")};for item in screening{try item.validate()}
        guard managementIPv4.count<=8,managementIPv4.allSatisfy({IPv4.isPublicAddress($0) && !WebsiteBootstrapRequest.isClaudeAddress($0)}),managementIPv4.isEmpty || (tunnel==nil && !paused && !bootstrap && screening.isEmpty) else{throw ChengluError.message("官网管理例外仅允许阻断态的固定 IPv4 HTTPS 服务。")}
        if !captiveResolvers.isEmpty {try CaptivePolicy.validateResolvers(captiveResolvers);guard paused,tunnel != nil,!preactivation,!bootstrap else{throw ChengluError.message("认证DNS例外只能用于有TUN的临时暂停。")}}
        if let t=tunnel {guard t.range(of:#"^utun[0-9]{1,4}$"#,options:.regularExpression) != nil else{throw ChengluError.message("无法确认本实例的TUN接口。")}}
        guard claudeIPv4.count<=256,claudeIPv4.allSatisfy(IPv4.isPublicAddress) else{throw ChengluError.message("Claude地址缓存无效。")}
        let claudeTable=Array(Set(claudeIPv4Ranges+claudeIPv4.map{$0+"/32"})).sorted().joined(separator:", ")
        var rows=["# Owned by Chenglu; load only into \(anchor)","table <chenglu_claude> persist const { \(claudeTable) }","pass out quick on { awdl0 llw0 } inet6 from fe80::/10 to { fe80::/10 ff02::/16 } no state label \"chenglu_awdl\"","block drop out quick on ! lo0 inet6 all label \"chenglu_ipv6\""]
        if let t=tunnel {rows.append("pass out quick on \(t) inet all no state label \"chenglu_tun\"")}
        if paused || !managementIPv4.isEmpty{rows.append("block drop out quick on ! lo0 inet to <chenglu_claude> label \"chenglu_claude_lock\"")}
        for address in captiveResolvers {rows.append("pass out quick on ! lo0 inet proto { tcp udp } to \(address) port 53 user 0 group \(engineGID) keep state (if-bound) label \"chenglu_wifi_dns\"")}
        rows.append("block drop out quick on ! lo0 inet proto { tcp udp } to any port { 53 853 } label \"chenglu_dns\"")
        rows.append("pass out quick on ! lo0 inet proto udp from any port 68 to 255.255.255.255 port 67 no state label \"chenglu_dhcp\"")
        if bootstrap {rows.append("pass out quick on ! lo0 inet proto tcp to \(BootstrapResolverPolicy.address) port 443 user 0 group \(engineGID) keep state (if-bound) label \"chenglu_bootstrap\"")}
        for e in endpoints {rows.append("pass out quick on ! lo0 inet proto \(e.transport) to \(e.address) port \(e.port) user 0 group \(engineGID) keep state (if-bound) label \"chenglu_node\"")}
        for ip in Set(managementIPv4).sorted(){rows.append("pass out quick on ! lo0 inet proto tcp to \(ip) port 443 user 0 group \(managementGID) keep state (if-bound) label \"chenglu_management\"")}
        for e in screening{rows.append("pass out quick on ! lo0 inet proto \(e.transport) to \(e.address) port \(e.port) user 0 group \(screeningGID) keep state (if-bound) label \"chenglu_screening\"")}
        if allowLAN {rows.append("pass out quick on ! lo0 inet proto udp to 224.0.0.251 port 5353 no state label \"chenglu_mdns\"")}
        for cidr in Set((allowLAN ? lan : []) + exceptions).sorted() { rows.append("pass out quick on ! lo0 inet to \(cidr) keep state (if-bound) label \"chenglu_exception\"") }
        // During selective pause, all traffic still enters TUN. DIRECT is performed
        // by the engine; allowing physical IPv4 is an explicit paused-state policy.
        if paused { rows.append("pass out quick on ! lo0 inet proto { tcp udp } all user 0 group \(engineGID) keep state (if-bound) label \"chenglu_paused_ipv4\"") }
        rows.append("block drop out quick on ! lo0 inet all label \"chenglu_fail_closed\"")
        return rows.joined(separator:"\n")+"\n"
    }
    static func validateRootRules(_ rules:String, existingAnchors:String, ownActive:Bool) throws {
        let lines=rules.components(separatedBy:.newlines).map{$0.trimmingCharacters(in:.whitespaces)}.filter{!$0.isEmpty && !$0.hasPrefix("#")}
        guard lines.contains(where:{$0 == "anchor \"com.apple/*\" all" || $0 == "anchor \"com.apple/*\""}) else {throw ChengluError.message("当前PF主规则没有可用的系统anchor入口，未更改防火墙。")}
        guard !lines.contains(where:{$0.hasPrefix("pass") || $0.hasPrefix("block") || $0.hasPrefix("set skip")}) else {throw ChengluError.message("检测到现有网络过滤规则，无法安全叠加澄路。请先正常退出其他网络接管软件。")}
        let anchors=existingAnchors.components(separatedBy:.newlines).map{$0.trimmingCharacters(in:.whitespacesAndNewlines)}.filter{!$0.isEmpty}
        guard !anchors.contains(where:{$0 != "com.apple" && $0 != anchor && !$0.hasPrefix("com.apple/")}) else{throw ChengluError.message("检测到其他PF防护规则。请先正常退出对应客户端。")}
        if !ownActive && anchors.contains(anchor) {throw ChengluError.message("检测到澄路规则残留；请先使用恢复工具。")}
    }
}

enum IPv6 {
    static func isAddress(_ text:String)->Bool {var address=in6_addr();return text.withCString{inet_pton(AF_INET6,$0,&address)}==1}
}
