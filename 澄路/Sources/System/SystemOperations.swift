import Foundation
import CryptoKit
import SystemConfiguration
import Darwin

struct CommandResult {let code:Int32;let output:String}
enum SystemCommand {
    static func run(_ path:String,_ args:[String],timeout:TimeInterval=12)throws->CommandResult {
        let p=Process();p.executableURL=URL(fileURLWithPath:path);p.arguments=args
        let file=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-system-"+UUID().uuidString)
        guard FileManager.default.createFile(atPath:file.path,contents:nil,attributes:[.posixPermissions:0o600]) else{throw ChengluError.message("无法建立临时输出。")}
        let handle=try FileHandle(forWritingTo:file);defer{try? handle.close();try? FileManager.default.removeItem(at:file)}
        p.standardOutput=handle;p.standardError=handle;p.standardInput=FileHandle.nullDevice
        p.environment=["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","HOME":"/var/root","LC_ALL":"C"]
        let completed=DispatchSemaphore(value:0)
        p.terminationHandler={_ in completed.signal()}
        try p.run()
        if completed.wait(timeout:.now()+timeout) == .timedOut {p.terminate();Thread.sleep(forTimeInterval:0.1);if p.isRunning{kill(p.processIdentifier,SIGKILL)};p.waitUntilExit();throw ChengluError.message("系统操作超时；恢复记录已保留。")}
        p.waitUntilExit();let reader=try FileHandle(forReadingFrom:file);defer{try? reader.close()};let data=try reader.read(upToCount:1024*1024) ?? Data()
        return CommandResult(code:p.terminationStatus,output:String(decoding:data,as:UTF8.self))
    }
    static func checked(_ path:String,_ args:[String],timeout:TimeInterval=12)throws->String {
        let result=try run(path,args,timeout:timeout);guard result.code==0 else{throw ChengluError.message("系统命令执行失败：\(URL(fileURLWithPath:path).lastPathComponent)（\(result.code)）。恢复记录已保留。")};return path == "/sbin/pfctl" ? result.output.components(separatedBy:.newlines).filter{!$0.hasPrefix("No ALTQ support") && !$0.hasPrefix("ALTQ related functions")}.joined(separator:"\n") : result.output
    }
}

enum GuardPaths {
    static let root=URL(fileURLWithPath:"/Library/Application Support/Chenglu/System")
    static let versions=root.appendingPathComponent("versions")
    static let version="0.3.2"
    static var installed:URL {versions.appendingPathComponent(version)}
    static var engine:URL {installed.appendingPathComponent("mihomo")}
    static var helper:URL {installed.appendingPathComponent("ChengluHelper")}
    static var runtime:URL {root.appendingPathComponent("runtime")}
    static var journal:URL {root.appendingPathComponent("journal.json")}
    static var rules:URL {root.appendingPathComponent("rules.pf")}
    static let launchPlist=URL(fileURLWithPath:"/Library/LaunchDaemons/com.fengyu.chenglu.daemon.plist")
    static func ensureRootDirectory(_ url:URL)throws {
        let fm=FileManager.default
        if fm.fileExists(atPath:url.path){let attrs=try fm.attributesOfItem(atPath:url.path);guard attrs[.type] as? FileAttributeType == .typeDirectory,(attrs[.ownerAccountID] as? NSNumber)?.intValue==0 else{throw ChengluError.message("系统服务目录归属异常。")}}
        else {try fm.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700,.ownerAccountID:0,.groupOwnerAccountID:0])}
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:url.path)
    }
    static func write(_ data:Data,to url:URL)throws {try data.write(to:url,options:.atomic);try FileManager.default.setAttributes([.posixPermissions:0o600,.ownerAccountID:0,.groupOwnerAccountID:0],ofItemAtPath:url.path)}
}

struct GuardJournal:Codable {
    var status=GuardStatus()
    var options=GuardOptions()
    var secret=UUID().uuidString+UUID().uuidString
    var endpoints=[GuardEndpoint]()
    var originalDNS:Data?=nil
    var appliedDNS:Data?=nil
    var originalTimezone:String?=nil
    var appliedTimezone:String?=nil
    var rulesDigest:String?=nil
    var claudeIPv4:[String]?=nil
    var claudeResolvedAt:Date?=nil
    var captiveResolvers:[String]?=nil
    var captiveNetwork:String?=nil
    var pfToken:String?=nil
    var pfBootSession:String?=nil
    var installedAt=Date()
    var nodesJSON:Data?=nil
    var business:BusinessBinding?=nil
    var reputation:ReputationBinding?=nil
    var reputationExcludedIP:String?=nil
    var screeningEndpoints:[GuardEndpoint]?=nil
    var managementIPv4:[String]?=nil
    var desired="idle"
    var failures=0
    var enginePID:Int32?=nil
    var selectedNode=ConfigFactory.automatic
    var preferredNode:String?=nil
    var automaticNode:String?=nil
    var lastAutomaticSwitch:Date?=nil
    var usageSession:String?=nil
    var trafficEpoch:String?=nil
    var trafficLedger:TrafficLedger?=nil
    var totalUpload:Int64=0
    var totalDownload:Int64=0
    var ownerUID:UInt32=0
    mutating func migrateTraffic() {
        guard trafficLedger==nil else{return}
        if usageSession==nil{usageSession=UUID().uuidString}
        var ledger=TrafficLedger()
        if let pid=enginePID{ledger.baselineEpoch=trafficEpoch ?? "legacy-\(pid)"}
        if ownerUID>0,totalUpload>0 || totalDownload>0 {
            ledger.entries.append(TrafficEntry(owner:ownerUID,session:usageSession!,day:nil,licenseID:nil,binding:business,upload:totalUpload,download:totalDownload))
        }
        trafficLedger=ledger
    }
    func save()throws {try GuardPaths.write(JSONEncoder().encode(self),to:GuardPaths.journal)}
}

enum NetworkSystem {
    static func networkConflicts(ownPID:Int32?=nil,ownTunnel:String?=nil,ownedPIDs:Set<Int32>=[],includeProxies:Bool=true)throws->[String] {
        var reasons=[String]()
        if includeProxies{do{try proxyPreflight()}catch{reasons.append(error.localizedDescription)}}
        guard let store=SCDynamicStoreCreate(nil,"Chenglu conflict check" as CFString,nil,nil),let effective=SCDynamicStoreCopyProxies(store) as? [String:Any] else{throw ChengluError.message("无法核对当前有效代理，保持阻断。")}
        if includeProxies,["HTTPEnable","HTTPSEnable","SOCKSEnable","ProxyAutoConfigEnable","ProxyAutoDiscoveryEnable"].contains(where:{(effective[$0] as? NSNumber)?.boolValue==true}){reasons.append("当前有效系统代理或 PAC 已开启")}
        let vpn=try SystemCommand.checked("/usr/sbin/scutil",["--nc","list"],timeout:2)
        let v4=try SystemCommand.checked("/usr/sbin/netstat",["-rn","-f","inet"],timeout:2)
        let v6=try SystemCommand.checked("/usr/sbin/netstat",["-rn","-f","inet6"],timeout:2)
        let processes=try SystemCommand.checked("/bin/ps",["-axo","pid=,comm="],timeout:2)
        let addressed=Set(interfaceAddresses().filter{entry in
            if entry.2==AF_INET{return !entry.1.hasPrefix("169.254.") && !entry.1.hasPrefix("127.")}
            let ip=entry.1.lowercased();return !ip.hasPrefix("fe80:") && !ip.hasPrefix("ff") && ip != "::1"
        }.map{$0.0})
        reasons += NetworkConflictPolicy.reasons(vpn:vpn,routes:v4+"\n"+v6,processes:processes,ownPID:ownPID,ownTunnel:ownTunnel,addressedTunnels:addressed,ownedPIDs:ownedPIDs)
        return Array(Set(reasons)).sorted()
    }
    static func networkIdentity()throws->String {
        let interface=try physicalInterface()
        let route=try SystemCommand.checked("/sbin/route",["-n","get","default"])
        let gateway=route.components(separatedBy:.newlines).first{$0.trimmingCharacters(in:.whitespaces).hasPrefix("gateway:")} ?? ""
        return interface+"|"+gateway.trimmingCharacters(in:.whitespaces)+"|"+interfaceAddresses().filter{$0.0==interface && $0.2==AF_INET}.map{$0.1}.sorted().joined(separator:",")
    }
    static func effectiveIPv4Resolvers()throws->[String] {
        guard let store=SCDynamicStoreCreate(nil,"Chenglu portal DNS" as CFString,nil,nil) else{throw ChengluError.message("无法读取当前网络DNS。")}
        for _ in 0..<10 {
            if let value=SCDynamicStoreCopyValue(store,"State:/Network/Global/DNS" as CFString) as? [String:Any],let servers=value["ServerAddresses"] as? [String] {
                let addresses=Array(Set(servers.filter{IPv4.isAddress($0)})).sorted()
                if (try? CaptivePolicy.validateResolvers(addresses)) != nil{return addresses}
            }
            Thread.sleep(forTimeInterval:0.2)
        }
        throw ChengluError.message("当前网络没有可确认的IPv4 DNS；保持阻断，请检查Wi-Fi设置。")
    }
    static var consoleUID:UInt32 {var uid:uid_t=0;var gid:gid_t=0;_ = SCDynamicStoreCopyConsoleUser(nil,&uid,&gid);return uid}
    static func proxyPreflight()throws {
        guard let preferences=SCPreferencesCreate(nil,"Chenglu preflight" as CFString,nil) else{throw ChengluError.message("无法核对现有系统代理，未接管网络。")}
        for service in SCNetworkServiceCopyAll(preferences) as? [SCNetworkService] ?? [] where SCNetworkServiceGetEnabled(service) {
            guard let proto=SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeProxies),let config=SCNetworkProtocolGetConfiguration(proto) as? [String:Any] else{continue}
            if ["HTTPEnable","HTTPSEnable","SOCKSEnable","ProxyAutoConfigEnable","ProxyAutoDiscoveryEnable"].contains(where:{(config[$0] as? NSNumber)?.boolValue==true}){throw ChengluError.message("已有系统代理或自动代理正在使用，请先在对应客户端正常断开，未修改其配置。")}
        }
    }
    static func physicalInterface()throws->String {
        let text=try SystemCommand.checked("/sbin/route",["-n","get","default"])
        guard let line=text.components(separatedBy:.newlines).first(where:{$0.trimmingCharacters(in:.whitespaces).hasPrefix("interface:")}),let name=line.split(separator:":").last.map({$0.trimmingCharacters(in:.whitespacesAndNewlines)}),name.range(of:#"^(en|bridge)[0-9]+$"#,options:.regularExpression) != nil else {throw ChengluError.message("默认网络正在由其他VPN/TUN接管，或没有可用物理网络。请先正常退出其他网络客户端。")}
        return name
    }
    static func interfaceAddresses()->[(String,String,Int32)] {
        var head:UnsafeMutablePointer<ifaddrs>?;guard getifaddrs(&head)==0,let first=head else{return []};defer{freeifaddrs(head)}
        var values=[(String,String,Int32)]();var ptr:UnsafeMutablePointer<ifaddrs>?=first
        while let item=ptr {defer{ptr=item.pointee.ifa_next};guard let a=item.pointee.ifa_addr else{continue};let family=Int32(a.pointee.sa_family);guard [AF_INET,AF_INET6].contains(family) else{continue};var host=[CChar](repeating:0,count:Int(NI_MAXHOST));if getnameinfo(a,socklen_t(a.pointee.sa_len),&host,socklen_t(host.count),nil,0,NI_NUMERICHOST)==0{values.append((String(cString:item.pointee.ifa_name),String(cString:host).components(separatedBy:"%")[0],family))}}
        return values
    }
    static func resolveIPv4(_ host:String)throws->[String] {
        if IPv4.isAddress(host){return [host]}
        let semaphore=DispatchSemaphore(value:0);var result:Result<[String],Error>?
        DispatchQueue.global(qos:.userInitiated).async {result=Result{try resolveIPv4Synchronously(host)};semaphore.signal()}
        guard semaphore.wait(timeout:.now()+8) == .success,let result else{throw ChengluError.message("节点IPv4解析超时，未切换出口。")}
        return try result.get()
    }
    private static func resolveIPv4Synchronously(_ host:String)throws->[String] {
        if IPv4.isAddress(host){return [host]}
        var hints=addrinfo();hints.ai_family=AF_INET;hints.ai_socktype=SOCK_STREAM
        var result:UnsafeMutablePointer<addrinfo>?;guard getaddrinfo(host,nil,&hints,&result)==0,let first=result else{throw ChengluError.message("某个节点无法解析IPv4地址，请检查订阅或当前网络。")};defer{freeaddrinfo(result)}
        var addresses=Set<String>();var ptr:UnsafeMutablePointer<addrinfo>?=first
        while let item=ptr{defer{ptr=item.pointee.ai_next};var output=[CChar](repeating:0,count:Int(INET_ADDRSTRLEN));item.pointee.ai_addr.withMemoryRebound(to:sockaddr_in.self,capacity:1){address in var value=address.pointee.sin_addr;if inet_ntop(AF_INET,&value,&output,socklen_t(output.count)) != nil{addresses.insert(String(cString:output))}}}
        guard !addresses.isEmpty else{throw ChengluError.message("节点没有IPv4地址；当前方案不使用IPv6出口。")};return addresses.sorted()
    }
    static func resolveNodes(_ input:[[String:Any]],resolver:(String)throws->[String]=NetworkSystem.resolveIPv4)throws->([[String:Any]],[GuardEndpoint]) {
        var nodes=[[String:Any]]();var endpoints=[GuardEndpoint]();var cache=[String:String]();let deadline=Date().addingTimeInterval(20)
        for source in input {
            guard Date()<deadline else{throw ChengluError.message("出口解析超过时限，请减少节点数量后重试。")}
            var node=source;let host=source["server"] as! String;let ip:String
            if let saved=cache[host]{ip=saved}else{guard let first=try resolver(host).first else{throw ChengluError.message("节点没有IPv4地址。")};ip=first;cache[host]=ip};let type=source["type"] as! String;let port=source["port"] as! Int
            node["server"]=ip
            if !IPv4.isAddress(host) {
                if ["vmess","vless"].contains(type),node["servername"]==nil {node["servername"]=host}
                if ["trojan","hysteria2","tuic","http"].contains(type),node["sni"]==nil {node["sni"]=host}
                if node["network"] as? String == "ws" {var ws=node["ws-opts"] as? [String:Any] ?? [:];var headers=ws["headers"] as? [String:String] ?? [:];if headers["Host"]==nil{headers["Host"]=host};ws["headers"]=headers;node["ws-opts"]=ws}
            }
            nodes.append(node)
            let protocols=["hysteria2","tuic"].contains(type) ? ["udp"] : type == "ss" ? ["tcp","udp"] : ["tcp"]
            for proto in protocols {let e=GuardEndpoint(address:ip,port:port,transport:proto);if !endpoints.contains(e){endpoints.append(e)}}
        }
        return (nodes,endpoints)
    }
    static func dnsConfigurations(includeDisabled:Bool=false)throws->[String:[String:Any]] {
        guard let prefs=SCPreferencesCreate(nil,"Chenglu DNS read" as CFString,nil) else{throw ChengluError.message("无法读取系统DNS配置。")}
        var result=[String:[String:Any]]()
        for service in SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] ?? [] where includeDisabled || SCNetworkServiceGetEnabled(service) {
            guard let interface=SCNetworkServiceGetInterface(service),let type=SCNetworkInterfaceGetInterfaceType(interface) as String?,[kSCNetworkInterfaceTypeEthernet as String,kSCNetworkInterfaceTypeIEEE80211 as String].contains(type),let id=SCNetworkServiceGetServiceID(service),let proto=SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeDNS) else{continue}
            result[id as String]=SCNetworkProtocolGetConfiguration(proto) as? [String:Any] ?? [:]
        }
        return result
    }
    static func applyDNS(_ values:[String:[String:Any]])throws {
        guard !values.isEmpty else{return}
        guard let prefs=SCPreferencesCreate(nil,"Chenglu DNS" as CFString,nil),SCPreferencesLock(prefs,true) else{throw ChengluError.message("网络设置正忙。")}
        var locked=true;defer{if locked{SCPreferencesUnlock(prefs)}}
        for service in SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] ?? [] {
            guard let id=SCNetworkServiceGetServiceID(service),let value=values[id as String],let proto=SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeDNS) else{continue}
            guard SCNetworkProtocolSetConfiguration(proto,value as CFDictionary) else{throw ChengluError.message("DNS写入失败，恢复记录已保留。")}
        }
        guard SCPreferencesCommitChanges(prefs),SCPreferencesApplyChanges(prefs) else{throw ChengluError.message("DNS生效失败，恢复记录已保留。")}
        SCPreferencesUnlock(prefs);locked=false
        try DNSRecoveryPolicy.verify(expected:values,actual:dnsConfigurations(includeDisabled:true))
    }
    static func captureAndApplyDNS(_ journal:inout GuardJournal)throws {
        let current=try dnsConfigurations();guard !current.isEmpty else{throw ChengluError.message("没有可接管的Wi-Fi或以太网DNS服务。")}
        var (original,applied)=try DNSRecoveryPolicy.snapshots(original:journal.originalDNS,applied:journal.appliedDNS)
        for (id,value) in current {if original[id]==nil{original[id]=value};var update=value;update["ServerAddresses"]=["127.0.0.1"];applied[id]=update}
        journal.originalDNS=try PropertyListSerialization.data(fromPropertyList:original,format:.binary,options:0)
        journal.appliedDNS=try PropertyListSerialization.data(fromPropertyList:applied,format:.binary,options:0)
        try journal.save();try applyDNS(applied.filter{current[$0.key] != nil})
    }
    static func restoreDNS(_ journal:GuardJournal)throws {
        // Preactivation never takes over DNS. Avoid enumerating/applying network
        // services when there is no owned snapshot; partial snapshots still fail.
        if journal.originalDNS==nil && journal.appliedDNS==nil{return}
        let values=try DNSRecoveryPolicy.restoration(original:journal.originalDNS,applied:journal.appliedDNS,current:dnsConfigurations(includeDisabled:true))
        try applyDNS(values)
    }
    static func clearExistingStates()throws {
        // Address-scoped clearing covers preexisting v4/v6 connections, both directions.
        for (_,address,family) in interfaceAddresses().filter({$0.0 != "lo0"}) {
            _ = try SystemCommand.checked("/sbin/pfctl",["-k",address])
            _ = try SystemCommand.checked("/sbin/pfctl",["-k",family == AF_INET6 ? "::/0" : "0.0.0.0/0","-k",address])
        }
    }
    static func firewallPreflight(ownActive:Bool,expectedEnginePID:Int32?=nil)throws {
        var rules=try SystemCommand.checked("/sbin/pfctl",["-sr"])
        let anchors=try SystemCommand.checked("/sbin/pfctl",["-s","Anchors"])
        if !ownActive && rules.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && anchors.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            let info=try SystemCommand.checked("/sbin/pfctl",["-s","info"])
            let nat=try SystemCommand.checked("/sbin/pfctl",["-sn"])
            guard info.contains("Status: Disabled"),nat.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{throw ChengluError.message("PF主入口缺失且存在活动状态，未重新加载系统防火墙。")}
            // Only initialize a confirmed empty, disabled ruleset. Leave this harmless
            // Apple wildcard entry in place on restoration; never flush global rules.
            let entry=GuardPaths.root.appendingPathComponent("empty-pf-entry.conf")
            try GuardPaths.write(Data("anchor \"com.apple/*\"\n".utf8),to:entry)
            _ = try SystemCommand.checked("/sbin/pfctl",["-n","-f",entry.path])
            _ = try SystemCommand.checked("/sbin/pfctl",["-f",entry.path])
            rules=try SystemCommand.checked("/sbin/pfctl",["-sr"])
        }
        try PFPolicy.validateRootRules(rules,existingAnchors:anchors,ownActive:ownActive)
        let children=try SystemCommand.checked("/sbin/pfctl",["-a","com.apple","-s","Anchors"])
        for child in children.components(separatedBy:.newlines).map({$0.trimmingCharacters(in:.whitespacesAndNewlines)}).filter({!$0.isEmpty}) {
            let full=child.hasPrefix("com.apple/") ? child : "com.apple/"+child
            guard full.range(of:#"^com\.apple/[A-Za-z0-9._/-]+$"#,options:.regularExpression) != nil else{throw ChengluError.message("PF子规则名称无法确认。")}
            if full == PFPolicy.anchor {continue}
            let other=try SystemCommand.checked("/sbin/pfctl",["-a",full+"/*","-sr"])+SystemCommand.checked("/sbin/pfctl",["-a",full,"-sr"])
            if other.components(separatedBy:.newlines).contains(where:{$0.trimmingCharacters(in:.whitespaces).hasPrefix("pass ") || $0.trimmingCharacters(in:.whitespaces).hasPrefix("block ")}) {throw ChengluError.message("其他PF子规则正在过滤网络，请先正常退出对应软件。")}
        }
        let recursive=try SystemCommand.checked("/sbin/pfctl",["-a","com.apple/*","-sr"])
        // Only an owned, persisted session may already have filtering rules.
        if !ownActive && recursive.components(separatedBy:.newlines).contains(where:{$0.trimmingCharacters(in:.whitespaces).hasPrefix("pass ") || $0.trimmingCharacters(in:.whitespaces).hasPrefix("block ")}) {throw ChengluError.message("已有PF出站过滤规则，不能与澄路并行接管。")}
        let interfaces=try SystemCommand.checked("/sbin/pfctl",["-v","-s","Interfaces"])
        var iface=""
        for line in interfaces.components(separatedBy:.newlines) {let clean=line.trimmingCharacters(in:.whitespaces);if !line.hasPrefix(" ") && !clean.isEmpty{iface=clean.components(separatedBy:CharacterSet.whitespaces).first ?? ""};if clean.lowercased().contains("skip") && iface != "lo0" {throw ChengluError.message("当前PF跳过了非回环接口，无法保证阻止绕行。")}}
        guard getgrgid(PFPolicy.engineGID)==nil else{throw ChengluError.message("内核专用GID已被系统占用。")}
        let processes=try SystemCommand.checked("/bin/ps",["-axo","pid=,gid=,comm="])
        for line in processes.components(separatedBy:.newlines) {
            let parts=line.split(maxSplits:2,whereSeparator:{$0==" " || $0=="\t"});guard parts.count==3,UInt32(parts[1])==PFPolicy.engineGID else{continue}
            guard ownActive,let expectedEnginePID,Int32(parts[0])==expectedEnginePID,String(parts[2])==GuardPaths.engine.path else{throw ChengluError.message("内核专用进程组已有其他进程，未接管网络。")}
        }
    }
    static func firewallMatches(_ journal:GuardJournal)throws->Bool {
        guard let expected=journal.rulesDigest else{return false}
        let info=try SystemCommand.checked("/sbin/pfctl",["-s","info"])
        guard info.contains("Status: Enabled") else{return false}
        let boot=try SystemCommand.checked("/usr/sbin/sysctl",["-n","kern.bootsessionuuid"]).trimmingCharacters(in:.whitespacesAndNewlines)
        guard boot==journal.pfBootSession else{return false}
        let actual=try SystemCommand.checked("/sbin/pfctl",["-a",PFPolicy.anchor,"-sr"])
        return SHA256.hash(data:Data(actual.utf8)).map{String(format:"%02x",$0)}.joined()==expected
    }
    static func loadFirewall(_ journal:inout GuardJournal,tunnel:String?,paused:Bool=false,bootstrap:Bool=false,captiveResolvers:[String]=[])throws {
        journal.status.firewallLoaded=false;journal.status.ipv6Blocked=false;try journal.save()
        let text=try PFPolicy.render(endpoints:journal.endpoints,tunnel:tunnel,allowLAN:journal.options.allowLAN,exceptions:journal.options.exceptions,paused:paused,preactivation:journal.desired=="preactivation",bootstrap:bootstrap,captiveResolvers:captiveResolvers,claudeIPv4:journal.claudeIPv4 ?? [],screening:journal.screeningEndpoints ?? [],managementIPv4:journal.managementIPv4 ?? [])
        try GuardPaths.write(Data(text.utf8),to:GuardPaths.rules)
        _ = try SystemCommand.checked("/sbin/pfctl",["-n","-a",PFPolicy.anchor,"-f",GuardPaths.rules.path])
        _ = try SystemCommand.checked("/sbin/pfctl",["-a",PFPolicy.anchor,"-f",GuardPaths.rules.path])
        let boot=try SystemCommand.checked("/usr/sbin/sysctl",["-n","kern.bootsessionuuid"]).trimmingCharacters(in:.whitespacesAndNewlines)
        if journal.pfBootSession != boot {journal.pfToken=nil;journal.pfBootSession=boot;try journal.save()}
        if journal.pfToken==nil {
            let result=try SystemCommand.checked("/sbin/pfctl",["-E"])
            guard let token=result.components(separatedBy:.newlines).first(where:{$0.contains("Token :")})?.split(separator:":").last?.trimmingCharacters(in:.whitespacesAndNewlines),UInt64(token) != nil else{throw ChengluError.message("PF没有返回本次启用凭据，恢复记录已保留。")}
            journal.pfToken=token;try journal.save()
        }
        let info=try SystemCommand.checked("/sbin/pfctl",["-s","info"])
        guard info.contains("Status: Enabled") else{journal.status.firewallLoaded=false;journal.status.ipv6Blocked=false;try journal.save();throw ChengluError.message("PF未启用，不能将连接标记为已保护。请使用恢复工具后重新连接。")}
        let actual=try SystemCommand.checked("/sbin/pfctl",["-a",PFPolicy.anchor,"-sr"])
        guard actual.contains("chenglu_ipv6"),actual.contains("chenglu_awdl"),actual.contains("chenglu_fail_closed"),((!paused && (journal.managementIPv4 ?? []).isEmpty) || actual.contains("chenglu_claude_lock")) else{throw ChengluError.message("防火墙规则读回不一致，未标记为已保护。")}
        journal.rulesDigest=SHA256.hash(data:Data(actual.utf8)).map{String(format:"%02x",$0)}.joined()
        try firewallPreflight(ownActive:true,expectedEnginePID:journal.enginePID)
        journal.status.firewallLoaded=true;journal.status.ipv6Blocked=true;try journal.save()
    }
    static func verifyNoOwnedFirewall()throws {
        for option in ["-sr","-sn"] {
            let rules=try SystemCommand.checked("/sbin/pfctl",["-a",PFPolicy.anchor,option])
            guard rules.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{throw ChengluError.message("澄路防火墙区域仍有规则，未删除恢复记录。")}
        }
    }
    static func releaseFirewall(_ journal:inout GuardJournal)throws {
        _ = try SystemCommand.checked("/sbin/pfctl",["-a",PFPolicy.anchor,"-F","rules"])
        let boot=try SystemCommand.checked("/usr/sbin/sysctl",["-n","kern.bootsessionuuid"]).trimmingCharacters(in:.whitespacesAndNewlines)
        if let token=journal.pfToken,journal.pfBootSession==boot {_ = try SystemCommand.checked("/sbin/pfctl",["-X",token])}
        journal.pfToken=nil;journal.pfBootSession=nil;journal.rulesDigest=nil
        journal.status.firewallLoaded=false;journal.status.ipv6Blocked=false;try journal.save()
    }
}
