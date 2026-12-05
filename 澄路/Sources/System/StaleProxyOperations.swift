import Foundation
import Darwin
import SystemConfiguration

extension NetworkSystem {
    private static func proxyListening(_ port:Int)->Bool {
        let fd=socket(AF_INET,SOCK_STREAM,0);guard fd>=0 else{return true};defer{close(fd)}
        _ = fcntl(fd,F_SETFL,O_NONBLOCK)
        var address=sockaddr_in();address.sin_len=UInt8(MemoryLayout<sockaddr_in>.size);address.sin_family=sa_family_t(AF_INET);address.sin_addr.s_addr=inet_addr("127.0.0.1");address.sin_port=UInt16(port).bigEndian
        let code=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}}
        if code==0{return true};if errno==ECONNREFUSED{return false};guard errno==EINPROGRESS else{return true}
        var descriptor=pollfd(fd:fd,events:Int16(POLLOUT),revents:0);guard poll(&descriptor,1,300)>0 else{return true}
        var error:Int32=0;var size=socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd,SOL_SOCKET,SO_ERROR,&error,&size)==0 else{return true};return error != ECONNREFUSED
    }
    static func cleanStaleProxies(uid:UInt32,undo:Bool)throws {
        guard geteuid()==0,uid==consoleUID else{throw ChengluError.message("仅当前用户授权后可调整残留代理。")}
        let file=GuardPaths.root.appendingPathComponent("stale-proxy-\(uid).plist")
        guard let prefs=SCPreferencesCreate(nil,"Chenglu stale proxy transaction" as CFString,nil),SCPreferencesLock(prefs,true) else{throw ChengluError.message("系统网络设置忙，请稍后重试。")}
        defer{SCPreferencesUnlock(prefs)}
        let services=SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] ?? []
        var protocols=[String:SCNetworkProtocol]()
        for service in services{if let id=SCNetworkServiceGetServiceID(service) as String?,let proto=SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeProxies){protocols[id]=proto}}
        let current=protocols.mapValues{SCNetworkProtocolGetConfiguration($0) as? [String:Any] ?? [:]}
        var expected=[String:[String:Any]]()
        if undo {
            if !FileManager.default.fileExists(atPath:file.path){return}
            let attrs=try FileManager.default.attributesOfItem(atPath:file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,(attrs[.ownerAccountID] as? NSNumber)?.intValue==0 else{throw ChengluError.message("备份归属不正确。")}
            guard let backup=try PropertyListSerialization.propertyList(from:Data(contentsOf:file),format:nil) as? [String:Any],let created=backup["created"] as? Date,(StaleProxyPolicy.canUndo(created:created) || backup["committed"] as? Bool==false),let pairs=backup["services"] as? [String:[String:Any]] else{throw ChengluError.message("撤销窗口已结束或备份不完整；原快照保留供恢复核对。")}
            for (id,pair) in pairs{guard let original=pair["original"] as? [String:Any],let applied=pair["applied"] as? [String:Any] else{throw ChengluError.message("代理备份不完整。")};if let value=current[id]{expected[id]=ProxyPlan.restore(original:original,applied:applied,current:value)}}
        }else{
            // A retry must never overwrite the snapshot of an incomplete transaction.
            if FileManager.default.fileExists(atPath:file.path){
                guard let backup=try PropertyListSerialization.propertyList(from:Data(contentsOf:file),format:nil) as? [String:Any],backup["committed"] as? Bool==true,let created=backup["created"] as? Date,!StaleProxyPolicy.canUndo(created:created) else{throw ChengluError.message("已有代理清理备份，请先撤销或等待撤销窗口结束。")}
            }
            let conflicts=try networkConflicts(includeProxies:false)
            var pairs=[String:[String:Any]]()
            for (id,value) in current{let applied=try StaleProxyPolicy.disabled(value,activeConflicts:conflicts,reachable:proxyListening);if !NSDictionary(dictionary:value).isEqual(to:applied){pairs[id]=["original":value,"applied":applied];expected[id]=applied}}
            // Nothing to clean is a successful no-op, not an administrator error.
            guard !pairs.isEmpty else{return}
            try GuardPaths.write(PropertyListSerialization.data(fromPropertyList:["created":Date(),"services":pairs,"committed":false],format:.binary,options:0),to:file)
        }
        for (id,value) in expected{guard let proto=protocols[id],SCNetworkProtocolSetConfiguration(proto,value as CFDictionary) else{throw ChengluError.message("代理变更未完成，原快照已保留，可重试撤销。")}}
        guard SCPreferencesCommitChanges(prefs),SCPreferencesApplyChanges(prefs) else{throw ChengluError.message("代理提交未完成，快照已保留。")}
        guard let verification=SCPreferencesCreate(nil,"Chenglu stale proxy readback" as CFString,nil) else{throw ChengluError.message("无法读回代理，快照保留。")}
        var actual=[String:[String:Any]]()
        for service in SCNetworkServiceCopyAll(verification) as? [SCNetworkService] ?? []{if let id=SCNetworkServiceGetServiceID(service) as String?,let proto=SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeProxies){actual[id]=SCNetworkProtocolGetConfiguration(proto) as? [String:Any] ?? [:]}}
        try ProxyRecoveryPolicy.verify(expected:expected,actual:actual)
        if undo{try FileManager.default.removeItem(at:file)}else{var backup=try PropertyListSerialization.propertyList(from:Data(contentsOf:file),format:nil) as! [String:Any];backup["committed"]=true;try GuardPaths.write(PropertyListSerialization.data(fromPropertyList:backup,format:.binary,options:0),to:file)}
    }
}
