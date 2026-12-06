import Foundation
import Darwin

/// Private, authenticated, no-TUN core. Only this process's probe requests use
/// the selected node; all outbound rules select that node with no direct fallback.
@MainActor
enum NodeScreeningRunner {
    static func freePort()throws->Int {
        let fd=socket(AF_INET,SOCK_STREAM,0);guard fd>=0 else{throw ChengluError.message("无法分配检测端口。")};defer{close(fd)}
        var a=sockaddr_in();a.sin_len=UInt8(MemoryLayout<sockaddr_in>.size);a.sin_family=sa_family_t(AF_INET);a.sin_addr.s_addr=inet_addr("127.0.0.1");a.sin_port=0
        guard withUnsafePointer(to:&a,{$0.withMemoryRebound(to:sockaddr.self,capacity:1){bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}})==0 else{throw ChengluError.message("检测端口绑定失败。")}
        var length=socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafeMutablePointer(to:&a,{$0.withMemoryRebound(to:sockaddr.self,capacity:1){getsockname(fd,$0,&length)}})==0 else{throw ChengluError.message("检测端口读取失败。")}
        return Int(UInt16(bigEndian:a.sin_port))
    }
    static func config(nodes:[[String:Any]],mixed:Int,controller:Int,secret:String,credential:String)throws->Data {
        let names=nodes.compactMap{$0["name"] as? String}
        return try JSONSerialization.data(withJSONObject:["mixed-port":mixed,"bind-address":"127.0.0.1","allow-lan":false,"authentication":[credential],"external-controller":"127.0.0.1:\(controller)","secret":secret,"mode":"rule","log-level":"silent","ipv6":false,"tun":["enable":false],"dns":["enable":false],"profile":["store-selected":false],"proxies":nodes,"proxy-groups":[["name":"SCREENING","type":"select","proxies":names,"empty-fallback":"REJECT"]],"rules":["MATCH,SCREENING"]],options:[.sortedKeys,.withoutEscapingSlashes])
    }
    static func run(nodes:[[String:Any]],source:Data,profileID:UUID,target:ScreeningTarget,engine:URL,helper:URL,root:URL,fixtureOrigin:String?=nil,protectedWorker:Bool=false,reportID:UUID=UUID(),sourceDigest:String?=nil,management:ScreeningManagement?=nil,progress:@escaping(Int,Int)->Void)async throws->NodeScreeningReport {
        guard ScreeningTarget.supported.contains(target) else{throw ChengluError.message("请选择 Claude 或 ChatGPT。") }
        guard !nodes.isEmpty,nodes.count<=256 else{throw ChengluError.message("节点数量超限。")}
        try management?.validate()
        let count=min(6,nodes.count)
        let context=NodeScreeningReport(id:reportID,profileID:profileID,sourceDigest:sourceDigest ?? NodeScreeningPolicy.digest(source),target:target,measuredAt:Date(),results:[])
        var queried=Set<String>(),receipts=[String:SignedEnvelope]()
        var pacer=ScreeningManagementPacer()
        var groups=Array(repeating:[[String:Any]](),count:count)
        var seen=Set<String>()
        for node in nodes{if seen.insert(try NodeScreeningPolicy.identity(node)).inserted{groups[(seen.count-1)%count].append(node)}}
        var completed=Array(repeating:0,count:count)
        let reports=try await withThrowingTaskGroup(of:(Int,NodeScreeningReport).self){group in
            for (index,batch) in groups.enumerated() where !batch.isEmpty {
                group.addTask { @MainActor in
                    let report=try await serial(nodes:batch,source:source,profileID:profileID,target:target,engine:engine,helper:helper,root:root,fixtureOrigin:fixtureOrigin,protectedWorker:protectedWorker,onPassed:{ip,port,credential,folder in
                        guard let management,queried.insert(ip).inserted else{return}
                        do{
                            let delay=pacer.delay(now:ProcessInfo.processInfo.systemUptime)
                            if delay>0{try await Task.sleep(nanoseconds:UInt64(delay*1_000_000_000))}
                            receipts[ip]=try await management.query(ip:ip,report:context,port:port,credential:credential,folder:folder)
                        }
                        catch is CancellationError{throw CancellationError()}
                        catch{/* Missing or invalid evidence never admits this IP. */}
                    }){done,_ in completed[index]=done;progress(completed.reduce(0,+),seen.count)}
                    return (index,report)
                }
            }
            var result=[(Int,NodeScreeningReport)]();for try await entry in group{result.append(entry)};return result.sorted{$0.0<$1.0}.map(\.1)
        }
        return NodeScreeningReport(id:reportID,profileID:profileID,sourceDigest:context.sourceDigest,target:target,measuredAt:Date(),results:reports.flatMap(\.results),reputation:receipts)
    }
    private static func serial(nodes:[[String:Any]],source:Data,profileID:UUID,target:ScreeningTarget,engine:URL,helper:URL,root:URL,fixtureOrigin:String?=nil,protectedWorker:Bool=false,onPassed:(String,Int,String,URL)async throws->Void,progress:(Int,Int)->Void)async throws->NodeScreeningReport {
        guard !nodes.isEmpty,nodes.count<=256,source.count<=ProfileImporter.maximumBytes else{throw ChengluError.message("检测节点数量或文件大小超限。")}
        // Only isolated tests use a loopback origin; no app setting exposes this.
        if let fixtureOrigin{guard let url=URLComponents(string:fixtureOrigin),url.scheme=="http",url.host=="127.0.0.1",url.port != nil,url.path.isEmpty,url.query==nil,url.fragment==nil,url.user==nil,url.password==nil else{throw ChengluError.message("检测夹具必须是明确的回环HTTP端口。")}}
        let version=try await CancellableCommand.run("/usr/bin/curl",["--disable","--version"],timeout:2)
        guard SpeedTestPolicy.supportsBoundedDownload(version.output) else{throw ChengluError.message("检测需要curl 8.4或更高版本以限制探测响应大小。")}
        let folder=root.appendingPathComponent("screening-"+UUID().uuidString);try PrivateFiles.directory(folder)
        defer{try? FileManager.default.removeItem(at:folder)}
        var results=[NodeScreeningResult](),valid=[(String,String,[String:Any])](),seen=Set<String>()
        for node in nodes {
            let id=try NodeScreeningPolicy.identity(node),name=String((node["name"] as? String ?? "未命名线路").prefix(100))
            guard seen.insert(id).inserted else{continue}
            do{if SubscriptionCatalog.metadata(name){throw ChengluError.message("订阅信息占位条目，不作为连接线路。")};var clean=try NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":[node]]))[0];clean["name"]="scan-"+id;valid.append((id,name,clean))}
            catch{results.append(NodeScreeningResult(id:id,name:name,verdict:.excluded,reason:(error as? ChengluError)?.localizedDescription ?? "节点协议或安全参数不受支持，未发起连接。",ipv4:nil,country:nil,latencies:[],httpStatus:nil))}
        }
        if valid.isEmpty{return NodeScreeningReport(profileID:profileID,sourceDigest:NodeScreeningPolicy.digest(source),target:target,measuredAt:Date(),results:results)}
        let mixed=try freePort();var controller=try freePort();while controller==mixed{controller=try freePort()}
        let secret=UUID().uuidString+UUID().uuidString,credential="scan:"+UUID().uuidString
        let configURL=folder.appendingPathComponent("config.json");try PrivateFiles.write(config(nodes:valid.map{$0.2},mixed:mixed,controller:controller,secret:secret,credential:credential),to:configURL)
        let process=Process();process.executableURL=helper;process.arguments=[protectedWorker ? "screening-watch" : "watch",String(getpid()),engine.path,folder.path,configURL.path];process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice;process.standardInput=FileHandle.nullDevice
        try process.run()
        defer{if process.isRunning{process.terminate();process.waitUntilExit()}}
        let configuration=URLSessionConfiguration.ephemeral;configuration.connectionProxyDictionary=["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0];configuration.timeoutIntervalForRequest=2
        let session=URLSession(configuration:configuration);defer{session.invalidateAndCancel()}
        func api(_ path:String,method:String="GET",body:[String:Any]?=nil)async throws {
            var request=URLRequest(url:URL(string:"http://127.0.0.1:\(controller)"+path)!);request.httpMethod=method;request.setValue("Bearer "+secret,forHTTPHeaderField:"Authorization")
            if let body{request.httpBody=try JSONSerialization.data(withJSONObject:body);request.setValue("application/json",forHTTPHeaderField:"Content-Type")}
            let (_,response)=try await session.data(for:request);guard let http=response as? HTTPURLResponse,(200...299).contains(http.statusCode) else{throw ChengluError.message("检测内核响应异常。")}
        }
        var ready=false
        for _ in 0..<30 {try Task.checkCancellation();guard process.isRunning else{break};if (try? await api("/version")) != nil{ready=true;break};try await Task.sleep(nanoseconds:100_000_000)}
        guard ready else{throw ChengluError.message("独立检测内核未能启动。")}
        let args=["--disable","-4","--silent","--proto",fixtureOrigin==nil ? "=https" : "=http","--connect-timeout","4","--max-time","8","--max-filesize","4096","--noproxy","","--proxy","http://127.0.0.1:\(mixed)","--proxy-user",credential]
        let trace=fixtureOrigin.map{$0+"/trace"} ?? "https://www.cloudflare.com/cdn-cgi/trace",ipify=fixtureOrigin.map{$0+"/ipify"} ?? "https://api.ipify.org",targetURL=fixtureOrigin.map{$0+"/target"} ?? target.url
        for (id,name,node) in valid {
            try Task.checkCancellation();progress(results.count,nodes.count)
            try await api("/proxies/SCREENING",method:"PUT",body:["name":node["name"]!]);try await api("/connections",method:"DELETE")
            var addresses=[String](),latencies=[Double](),country:String?
            for endpoint in [trace,ipify,trace] {
                try Task.checkCancellation();let start=DispatchTime.now().uptimeNanoseconds
                if let result=try? await CancellableCommand.run("/usr/bin/curl",args+["--fail",endpoint],timeout:10),result.status==0 {
                    let lines=result.output.components(separatedBy:.newlines)
                    let ip=endpoint==ipify ? result.output.trimmingCharacters(in:.whitespacesAndNewlines) : lines.first(where:{$0.hasPrefix("ip=")}).map{String($0.dropFirst(3))} ?? ""
                    addresses.append(ip);latencies.append(Double(DispatchTime.now().uptimeNanoseconds-start)/1_000_000_000)
                    if let loc=lines.first(where:{$0.hasPrefix("loc=")}){let code=String(loc.dropFirst(4));if code.count==2{country=code}}
                }
            }
            try Task.checkCancellation()
            let response=try? await CancellableCommand.run("/usr/bin/curl",args+["--head","--output","/dev/null","--max-filesize","0","--suppress-connect-headers","--write-out","\nSCREEN_STATUS:%{http_code}\nSCREEN_CHALLENGE:%header{cf-mitigated}",targetURL],timeout:10)
            let status=response?.status==0 ? response?.output.components(separatedBy:.newlines).last(where:{$0.hasPrefix("SCREEN_STATUS:")}).flatMap{Int($0.dropFirst(14))} : nil
            let row=NodeScreeningPolicy.evaluate(id:id,name:name,addresses:addresses,country:country,latencies:latencies,targetStatus:status,challenge:response?.output.lowercased().contains("screen_challenge:challenge")==true)
            results.append(row)
            if row.verdict != .excluded,addresses.count==3,Set(addresses).count==1,let ip=row.ipv4,NodeScreeningPolicy.publicIPv4(ip){try await onPassed(ip,mixed,credential,folder)}
        }
        try Task.checkCancellation();progress(nodes.count,nodes.count)
        return NodeScreeningReport(profileID:profileID,sourceDigest:NodeScreeningPolicy.digest(source),target:target,measuredAt:Date(),results:results)
    }
}
