import Foundation

enum GuardConfig {
    static let tunnel = "utun199"
    static let claudeDomains = ["claude.ai","claude.com","anthropic.com","claudeusercontent.com","statsig.anthropic.com"]
    static func make(nodes:[[String:Any]], endpoints:[GuardEndpoint], options:GuardOptions, secret:String, interface:String, paused:Bool=false, captiveResolvers:[String]=[], claudeIPv4:[String]=[],continuingSession:Bool=false) throws -> Data {
        try options.validate(allowExpiredReputation:continuingSession)
        guard claudeIPv4.count<=256,claudeIPv4.allSatisfy(IPv4.isPublicAddress) else{throw ChengluError.message("Claude 缓存地址无效。")}
        guard !nodes.isEmpty,!endpoints.isEmpty,interface.range(of:#"^[a-z][a-z0-9]{0,14}$"#,options:.regularExpression) != nil,secret.count>=32 else {throw ChengluError.message("系统防护配置不完整。")}
        // Validated IP-only providers cannot resolve/bootstrap outside the tunnel.
        guard nodes.allSatisfy({($0["server"] as? String).map(IPv4.isAddress)==true}) else{throw ChengluError.message("节点必须先解析为IPv4地址。")}
        var providerNodes=nodes
        for i in providerNodes.indices {providerNodes[i]["name"]="节点 / " + (nodes[i]["name"] as? String ?? "")}
        let names=providerNodes.compactMap{$0["name"] as? String}
        let selected=try LinePolicy.selection(options.selectedLine,names:names)
        let choices=[selected]+([ConfigFactory.automatic]+names).filter{$0 != selected}
        var rules=["IP-CIDR6,::/0,REJECT,no-resolve","IP-CIDR,1.1.1.1/32,"+ConfigFactory.choice+",no-resolve"]
        if paused {
        for cidr in PFPolicy.claudeIPv4Ranges+claudeIPv4.map({$0+"/32"}) {rules.append("IP-CIDR,\(cidr),\(ConfigFactory.choice),no-resolve")}
        for domain in claudeDomains {rules.append("DOMAIN-SUFFIX,\(domain),\(ConfigFactory.choice)")}
        for process in ["Claude","claude","Claude Helper","Claude Helper (Renderer)","Claude Cowork","Claude Cowork Helper","cowork","claude-cowork"] {rules.append("PROCESS-NAME,\(process),\(ConfigFactory.choice)")}
        }
        if options.allowLAN {rules.append("IP-CIDR,224.0.0.251/32,DIRECT,no-resolve");for cidr in PFPolicy.lan {rules.append("IP-CIDR,\(cidr),DIRECT,no-resolve")}}
        for cidr in options.exceptions {rules.append("IP-CIDR,\(cidr),DIRECT,no-resolve")}
        rules.append("MATCH," + (paused ? "DIRECT" : ConfigFactory.choice))
        var data:[String:Any]=[
            "mixed-port":options.mixedPort,"allow-lan":false,"bind-address":"127.0.0.1",
            "external-controller":"127.0.0.1:\(options.controllerPort)","secret":secret,
            "mode":"rule","log-level":"silent","ipv6":false,"find-process-mode":paused ? "always" : "off","interface-name":interface,
            "profile":["store-selected":false,"store-fake-ip":false],
            "tun":["enable":true,"device":tunnel,"stack":"gvisor","auto-route":true,"auto-detect-interface":false,"dns-hijack":["any:53","tcp://any:53"],"mtu":1500,"route-exclude-address":Array(Set(endpoints.map{$0.address+"/32"}+(options.allowLAN ? PFPolicy.lan+["224.0.0.251/32"] : [])+options.exceptions)).sorted()],
            "dns":["enable":true,"listen":"127.0.0.1:53","ipv6":false,"enhanced-mode":"fake-ip","fake-ip-range":"198.18.0.1/16","respect-rules":true,"use-hosts":false,"use-system-hosts":false,"nameserver":["https://1.1.1.1/dns-query#"+ConfigFactory.choice],"proxy-server-nameserver":["rcode://refused"],"default-nameserver":["tcp://127.0.0.1:9"],"fake-ip-filter":["*.local","localhost"]],
            "sniffer":["enable":true,"sniff":["TLS":["ports":[443]],"HTTP":["ports":[80,8080]],"QUIC":["ports":[443]]],"force-dns-mapping":true,"parse-pure-ip":true,"override-destination":false],
            "proxies":providerNodes,
            "proxy-groups":[["name":ConfigFactory.choice,"type":"select","proxies":choices,"empty-fallback":"REJECT"],["name":ConfigFactory.automatic,"type":"select","proxies":names,"empty-fallback":"REJECT"]],
            "rules":rules
        ]
        if !captiveResolvers.isEmpty {
            try CaptivePolicy.validateResolvers(captiveResolvers)
            guard paused else{throw ChengluError.message("认证DNS不能混入完整防护。")}
            var dns=data["dns"] as! [String:Any]
            dns["nameserver"]=captiveResolvers.map{"udp://"+$0+"#DIRECT"}
            dns["nameserver-policy"]=Dictionary(uniqueKeysWithValues:claudeDomains.map{("+."+$0,["https://1.1.1.1/dns-query#"+ConfigFactory.choice])})
            data["dns"]=dns
        }
        try validateSafety(data)
        return try JSONSerialization.data(withJSONObject:data,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
    }
    static func validateSafety(_ data:[String:Any])throws {
        guard data["ipv6"] as? Bool==false,let profile=data["profile"] as? [String:Any],profile["store-selected"] as? Bool==false,profile["store-fake-ip"] as? Bool==false,let tun=data["tun"] as? [String:Any],tun["auto-route"] as? Bool==true,let dns=data["dns"] as? [String:Any],dns["proxy-server-nameserver"] as? [String]==["rcode://refused"],dns["default-nameserver"] as? [String]==["tcp://127.0.0.1:9"] else{throw ChengluError.message("配置安全自检失败，未写入内核配置。")}
    }
}
