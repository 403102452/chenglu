import Foundation
import CryptoKit
import SystemConfiguration
import Darwin


final class GuardService {
    private let queue=DispatchQueue(label:"com.fengyu.chenglu.guard-state")
    private var journal:GuardJournal
    private var process:Process?
    private var screeningProcess:Process?
    private var screeningStarted=Date.distantPast
    private var screeningSession:ProtectedScreeningSession?
    private var websiteResult:WebsiteBootstrapResult?
    private var activationResult:WebsiteActivationResult?
    private var timer:DispatchSourceTimer?
    private var firewallWatchdog=FirewallWatchdog()
    private var lastReputationAttempt=Date.distantPast
    private var reputationPending=false
    private var lastHealth=Date.distantPast
    private var lastPersist=Date.distantPast
    private var lastUsageRetry=Date.distantPast
    private var usageRetryCursor=0
    private var usageSyncFailed=false
    private var fallbackCursor=0
    private var captiveDeadline:Double?
    private var captiveLastProbe=Double.zero
    private let observation=GuardObservation()
    private let clock=GuardClock()
    private let fm=FileManager.default
    private var executableDigest=""
    private var engineDigest=""
    init()throws {
        try GuardPaths.ensureRootDirectory(GuardPaths.root);try GuardPaths.ensureRootDirectory(GuardPaths.runtime)
        if fm.fileExists(atPath:GuardPaths.journal.path) {
            let attrs=try fm.attributesOfItem(atPath:GuardPaths.journal.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,(attrs[.ownerAccountID] as? NSNumber)?.intValue==0 else{throw ChengluError.message("恢复记录归属不正确。")}
            journal=try JSONDecoder().decode(GuardJournal.self,from:Data(contentsOf:GuardPaths.journal))
        }else{journal=GuardJournal()}
        journal.status.installed=true
    }
    func run()throws {
        guard getuid()==0 else{throw ChengluError.message("防护服务需要系统权限。")}
        executableDigest=SHA256.hash(data:try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath())).map{String(format:"%02x",$0)}.joined()
        engineDigest=SHA256.hash(data:try Data(contentsOf:GuardPaths.engine)).map{String(format:"%02x",$0)}.joined()
        if fm.fileExists(atPath:GuardIPC.path) {
            let attrs=try fm.attributesOfItem(atPath:GuardIPC.path)
            guard attrs[.type] as? FileAttributeType == .typeSocket,(attrs[.ownerAccountID] as? NSNumber)?.intValue==0 else{throw ChengluError.message("本机通信路径归属异常。")}
            // launchd owns the singleton. A live listener must not be replaced.
            if (try? GuardIPC.request(["action":"status"])) != nil {throw ChengluError.message("已有防护后台正在运行。")}
            try fm.removeItem(atPath:GuardIPC.path)
        }
        let fd=socket(AF_UNIX,SOCK_STREAM,0);guard fd>=0 else{throw ChengluError.message("无法创建后台通信端点。")};defer{close(fd)}
        var address=GuardIPC.address()
        let result=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){bind(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))}}
        guard result==0,chmod(GuardIPC.path,0o666)==0,listen(fd,16)==0 else{throw ChengluError.message("无法监听本机防护请求。")}
        queue.async {self.recoverStartup()}
        let timer=DispatchSource.makeTimerSource(queue:queue);timer.schedule(deadline:.now()+2,repeating:2);timer.setEventHandler{self.tick()};timer.resume();self.timer=timer
        while true {
            let client=accept(fd,nil,nil);if client<0{if errno==EINTR{continue};throw ChengluError.message("后台通信异常。")}
            GuardIPC.configure(client)
            DispatchQueue.global(qos:.userInitiated).async {defer{close(client)};var uid:uid_t=0;var gid:gid_t=0
                guard getpeereid(client,&uid,&gid)==0,(uid==0 || uid==NetworkSystem.consoleUID) else {try? GuardIPC.writeMessage(client,["ok":false,"error":"无权访问当前用户防护会话。"]);return}
                do {let request=try GuardIPC.readMessage(client)
                    var trusted=false
                    let routine=["client-control-access","client-control"].contains(request["action"] as? String ?? "")
                    if routine || ["preactivation-access","preactivation-set"].contains(request["action"] as? String ?? ""),
                       let grant=try? PreactivationGrant.read(GuardPaths.root.appendingPathComponent(routine ? "routine-client.json":"preactivation-client.json")),
                       let hash=try? PreactivationAuthorization.peerHash(socket:client) {
                        trusted=grant.permits(uid:uid,console:NetworkSystem.consoleUID,codeHash:hash)
                    }
                    let response=try self.queue.sync{try self.transaction(request,peer:uid,preactivationTrusted:trusted)};try GuardIPC.writeMessage(client,["ok":true,"data":response])}
                catch {try? GuardIPC.writeMessage(client,["ok":false,"error":error.localizedDescription])}
            }
        }
    }
    private func transaction(_ request:[String:Any],peer:uid_t,preactivationTrusted:Bool=false)throws->[String:Any] {
        do{return try handle(request,peer:peer,preactivationTrusted:preactivationTrusted)}catch{
            // Once a network mutation begins, failures must close the physical path
            // immediately instead of waiting for the periodic health check.
            if peer==0,journal.desired != "idle",["website-config","website-activate","switch","pause","wifi-login","resume","block","start","preactivate"].contains(request["action"] as? String ?? "") {
                closeAfterFailure(error)
            }
            throw error
        }
    }
    func emergencyRestore(uid:UInt32)throws {
        try GuardInstall.requireAdmin(uid)
        guard journal.ownerUID==0 || journal.ownerUID==uid else{throw ChengluError.message("恢复记录属于另一用户。")}
        try restore()
    }
    func verifyRemovalReady()throws {
        guard journal.desired=="idle",journal.enginePID==nil,journal.originalDNS==nil,journal.appliedDNS==nil,journal.originalTimezone==nil,journal.appliedTimezone==nil,journal.rulesDigest==nil,journal.pfToken==nil,journal.managementIPv4==nil,!journal.status.dnsApplied,!journal.status.firewallLoaded else{throw ChengluError.message("仍有未完成的网络恢复记录，未卸载后台文件。")}
        try NetworkSystem.verifyNoOwnedFirewall()
    }
    private func inspectNetworkConflicts()throws {
        do {
            let alive=coreIsAlive()
            let conflicts=try NetworkSystem.networkConflicts(ownPID:alive ? journal.enginePID : nil,ownTunnel:alive ? journal.status.tunnel : nil,ownedPIDs:try screeningOwnedPIDs())
            journal.status.networkConflicts=conflicts;journal.status.networkConflictCheckedAt=Date()
            guard conflicts.isEmpty else{throw ChengluError.message("检测到其他 VPN/代理冲突，已禁止连接和 Claude 登录。请先正常退出对应客户端："+conflicts.joined(separator:"；"))}
        }catch{
            if journal.status.networkConflicts?.isEmpty != false{journal.status.networkConflicts=["网络冲突检查未完成"];journal.status.networkConflictCheckedAt=nil}
            throw error
        }
    }
    private func statusObject()->[String:Any] {
        var status=journal.status;status.apiSecret=nil;status.coverageContext=nil;status.owner=journal.ownerUID;status.pauseUntil=journal.options.pauseUntil
        if journal.ownerUID==NetworkSystem.consoleUID {
            status.usage=journal.trafficLedger?.summary(owner:journal.ownerUID);status.usageSyncFailed=usageSyncFailed
            status.coverageContext=ProtectionCoverageContext.make(reputation:journal.reputation,business:journal.business,nodes:journal.nodesJSON,generation:status.generation)
        }
        var object=(try? JSONSerialization.jsonObject(with:JSONEncoder().encode(status)) as? [String:Any]) ?? [:]
        object["serviceVersion"]=GuardPaths.version;object["serviceExecutableDigest"]=executableDigest;object["serviceEngineDigest"]=engineDigest;return object
    }
    private func handle(_ req:[String:Any],peer:uid_t,preactivationTrusted:Bool=false)throws->[String:Any] {
        let action=req["action"] as? String ?? ""
        if action=="client-control-access" {return ["trusted":preactivationTrusted,"protocol":1,"status":statusObject()]}
        if action=="client-control" {
            let payload=try RoutineControlPolicy.payload(req,uid:peer,console:NetworkSystem.consoleUID,owner:journal.ownerUID,desired:journal.desired,trusted:preactivationTrusted)
            return try transaction(payload,peer:0)
        }

        if action=="preactivation-access" {
            return ["trusted":preactivationTrusted,"status":statusObject()]
        }
        if action=="preactivation-set" {
            let enabled=try PreactivationControlPolicy.validate(req,uid:peer,console:NetworkSystem.consoleUID,owner:journal.ownerUID,desired:journal.desired,trusted:preactivationTrusted)
            guard screeningProcess==nil else{throw ChengluError.message("请先取消节点检测，再切换开通前阻断。")}
            do {
                if enabled{try startPreactivation(uid:peer)}else{try restore()}
            }catch {
                if journal.desired != "idle"{closeAfterFailure(error)}
                throw error
            }
            // Return the resulting state directly; no duplicate process/route
            // scans or another authorization helper before updating the UI.
            return statusObject()
        }
        // Installation checks process identity/liveness, not network readiness.
        // Keep this root-only; normal status/start/login retain conflict checks.
        if action=="installation-status" {
            guard peer==0 else{throw ChengluError.message("安装状态只允许管理员安装器查询。")}
            return ["phase":journal.status.phase,"desired":journal.desired,"serviceExecutableDigest":executableDigest]
        }
        if action=="status" {do{try inspectNetworkConflicts()}catch{if journal.desired != "idle"{closeAfterFailure(error)}};return statusObject()}
        if action=="doctor" {
            guard DoctorExecutionPolicy.permitsRead(peer:peer,owner:journal.ownerUID,console:NetworkSystem.consoleUID) else{throw ChengluError.message("只读诊断仅允许当前登录用户查看本机或自己的防护会话。")}
            return try doctor()
        }
        guard peer==0 || (peer==journal.ownerUID && journal.ownerUID==NetworkSystem.consoleUID) else {throw ChengluError.message("该防护会话属于另一用户。")}
        if action=="website-activation-result" {
            guard let result=activationResult else{throw ChengluError.message("激活结果不存在，请用同一激活码重试。")}
            let credentials=try result.read(uid:peer==0 ? journal.ownerUID : peer,id:req["requestID"] as? String)
            activationResult=nil
            return try JSONSerialization.jsonObject(with:JSONEncoder().encode(credentials)) as! [String:Any]
        }
        if action=="website-config-result" {
            guard let result=websiteResult else{throw ChengluError.message("官网配置结果不存在，请重新同步。")}
            let envelope=try result.read(uid:peer==0 ? journal.ownerUID : peer,id:req["requestID"] as? String)
            websiteResult=nil
            return ["envelope":try JSONSerialization.jsonObject(with:JSONEncoder().encode(envelope))]
        }
        if action=="screening-status"{try requireScreening(req);return try screeningStatus()}
        if action=="screening-cancel"{try requireScreening(req);try finishScreening();return [:]}
        if action=="engine" {return try engineBridge(req)}
        if action=="time-check" {
            guard journal.desired=="protected",journal.status.phase=="protected",coreIsAlive() else{throw ChengluError.message("请先建立完整防护连接，再检查HTTPS参考时间。")}
            let measured=try clock.measure(port:journal.options.mixedPort,generation:journal.status.generation)
            return try JSONSerialization.jsonObject(with:JSONEncoder().encode(measured)) as! [String:Any]
        }
        if action=="deep-check-status" {var report=observation.status();report["contextUnchanged"]=(report["generation"] as? String)==journal.status.generation && journal.status.phase=="protected";return report}
        guard peer==0 else {throw ChengluError.message("更改系统防护需要macOS管理员授权。")}
        let owner=(req["uid"] as? NSNumber)?.uint32Value ?? 0
        guard owner>0, owner==NetworkSystem.consoleUID else{throw ChengluError.message("仅当前登录用户可以变更系统防护。")}
        if let expected=req["expectedGeneration"] as? String {
            guard expected==journal.status.generation,journal.status.phase=="protected",journal.ownerUID==owner else{throw ChengluError.message("连接已变化，未执行上一连接的后续操作。")}
        }
        if journal.desired != "idle",journal.ownerUID != owner {throw ChengluError.message("请先由原用户恢复其防护会话。")}
        guard screeningProcess==nil || ["stop","restore"].contains(action) else{throw ChengluError.message("节点探测仍在运行，请先取消探测。")}
        switch action {
        case "time-sync":
            guard journal.desired=="protected",journal.status.phase=="protected",coreIsAlive(),try NetworkSystem.firewallMatches(journal) else{throw ChengluError.message("校准需要稳定的完整防护连接及有效系统规则；暂停或阻断时不可执行。")}
            let reference=try clock.measure(port:journal.options.mixedPort,generation:journal.status.generation,force:true)
            // The helper obtains the time itself. No caller-supplied epoch or URL
            // is ever passed to settimeofday. Invalidate in-flight observations.
            journal.status.generation=UUID().uuidString;try journal.save()
            let residual=try clock.apply(reference)
            journal.status.clockCalibration=ClockCalibration(correctedAt:Date(),previousOffset:reference.offset,residual:residual,uncertainty:reference.uncertainty,sources:reference.sources)
            lastHealth = .distantPast;lastPersist = .distantPast;try journal.save()
        case "deep-check":
            guard journal.status.phase=="protected",let interface=journal.status.physicalInterface,coreIsAlive() else{throw ChengluError.message("深度检查需要稳定的完整防护连接。")}
            try observation.start(interface:interface,generation:journal.status.generation,physicalIPv4:NetworkSystem.interfaceAddresses().first(where:{$0.0==interface && IPv4.isAddress($0.1)})?.1,proxyPort:journal.options.mixedPort,rulesDigest:try NetworkSystem.firewallMatches(journal) ? journal.rulesDigest:nil,ipv6Available:physicalIPv6Available())
        case "proxy-clean","proxy-undo":
            guard ["idle","preactivation","blocked"].contains(journal.desired),!coreIsAlive(),screeningProcess==nil else{throw ChengluError.message("请先停止连接或进入阻断状态。")};try NetworkSystem.cleanStaleProxies(uid:owner,undo:action=="proxy-undo")
        case "website-activate":
            guard let id=(req["requestID"] as? String).flatMap(UUID.init(uuidString:)),let raw=req["activation"] else{throw ChengluError.message("激活请求无效。")}
            let intent=try JSONDecoder().decode(WebsiteActivationIntent.self,from:JSONSerialization.data(withJSONObject:raw));try intent.validate()
            guard try intent.installation==MachineIdentity.installation() else{throw ChengluError.message("激活请求不属于本机。")}
            if let current=journal.business {
                guard current.publicKeyPEM==intent.publicKeyPEM,current.websiteOrigin==intent.origin else{throw ChengluError.message("官网与当前绑定不一致，请先核实授权配置。")}
            }
            activationResult=nil
            let credentials=try websiteManagement(origin:intent.origin){ip,interface in
                let request=WebsiteActivationRequest(intent:intent,address:ip,interface:interface)
                try GuardPaths.write(JSONEncoder().encode(request),to:WebsiteBootstrapWorker.input)
                let result=try SystemCommand.run(GuardPaths.helper.path,["website-activate-worker"],timeout:15)
                guard result.code==0 else{throw ChengluError.message("官网激活未完成，防护保持阻断。请在五分钟内使用同一激活码重试；已绑定的授权请联系商家恢复。")}
                return try request.credentials(Data(contentsOf:WebsiteBootstrapWorker.output))
            }
            activationResult=WebsiteActivationResult(owner:owner,requestID:id,createdAt:Date(),credentials:credentials)
        case "website-config":
            guard let id=(req["requestID"] as? String).flatMap(UUID.init(uuidString:)),let binding=try bindingFromRequest(req),binding.websiteOrigin != nil else{throw ChengluError.message("官网配置请求无效。")}
            websiteResult=nil
            let envelope=try websiteConfiguration(binding)
            websiteResult=WebsiteBootstrapResult(owner:owner,requestID:id,createdAt:Date(),envelope:envelope)
        case "screening-start":try beginScreening(req)
        case "preactivate": try startPreactivation(uid:owner)
        case "start":
            guard ["idle","preactivation"].contains(journal.desired) else{throw ChengluError.message("已有系统防护会话；请切换出口或先彻底停止。")}
            guard let raw=req["provider"] as? [String:Any],let optionsObject=req["options"] as? [String:Any] else{throw ChengluError.message("缺少出口配置。")}
            var options=try JSONDecoder().decode(GuardOptions.self,from:JSONSerialization.data(withJSONObject:optionsObject))
            var binding=try bindingFromRequest(req)
            let provider:Data
            if var b=binding {let (data,expected)=try prepareBusiness(&b);binding=b;provider=data;options.expectedExitIPv4=expected}else{provider=try JSONSerialization.data(withJSONObject:raw)}
            let reputation=try admission(req,binding:binding,provider:provider,options:&options)
            let nodes=try NodePolicy.sanitize(provider);try start(nodes:nodes,options:options,uid:owner,business:binding,reputation:reputation)
        case "switch":
            guard !["idle","preactivation","captive"].contains(journal.desired),let raw=req["provider"] as? [String:Any],let optionsObject=req["options"] as? [String:Any] else{throw ChengluError.message("没有可切换的防护会话，或正在认证Wi-Fi；请先恢复完整防护。")}
            var options=try JSONDecoder().decode(GuardOptions.self,from:JSONSerialization.data(withJSONObject:optionsObject));try options.validate()
            var binding=try bindingFromRequest(req)
            let provider:Data
            if var b=binding {let (data,expected)=try prepareBusiness(&b);binding=b;provider=data;options.expectedExitIPv4=expected}else{provider=try JSONSerialization.data(withJSONObject:raw)}
            let reputation=try admission(req,binding:binding,provider:provider,options:&options)
            let input=try NodePolicy.sanitize(provider)
            // Blocked screening has stopped the DNS core. Bootstrap only through the
            // fixed, identity-restricted resolver while ordinary applications stay blocked.
            let (nodes,endpoints)=try journal.status.phase=="protected" && coreIsAlive() ? NetworkSystem.resolveNodes(input) : resolveWhileBlocked(input)
            let selected=try LinePolicy.selection(options.selectedLine,names:nodes.compactMap{($0["name"] as? String).map{"节点 / "+$0}})
            try NetworkSystem.loadFirewall(&journal,tunnel:nil);try NetworkSystem.clearExistingStates();try stopCore()
            journal.business=binding;journal.reputation=reputation;journal.reputationExcludedIP=nil;journal.options=options;journal.endpoints=endpoints;journal.nodesJSON=try JSONSerialization.data(withJSONObject:["proxies":nodes],options:.withoutEscapingSlashes);journal.selectedNode=selected;journal.preferredNode=journal.selectedNode==ConfigFactory.automatic ? nil : journal.selectedNode;journal.automaticNode=nil;journal.lastAutomaticSwitch=nil;journal.status.generation=UUID().uuidString;journal.status.exitIPv4=nil;journal.status.label=options.label;journal.desired="protected";try journal.save()
            try NetworkSystem.loadFirewall(&journal,tunnel:nil);try startCore();try NetworkSystem.captureAndApplyDNS(&journal);try checkHealth()
        case "wifi-login": try beginCaptive()
        case "pause":
            guard journal.desired=="protected",let minutes=req["minutes"] as? Int,[10,30,60].contains(minutes) else{throw ChengluError.message("当前不能暂停防护。")}
            refreshClaudeAddresses()
            journal.options.pauseUntil=Date().addingTimeInterval(Double(minutes*60));journal.desired="paused";journal.status.generation=UUID().uuidString;journal.status.phase="transitioning";try journal.save()
            try reloadCore(paused:true);try closeConnections();try NetworkSystem.clearExistingStates();try NetworkSystem.loadFirewall(&journal,tunnel:GuardConfig.tunnel,paused:true)
            journal.status.phase="paused";journal.status.mode="selective-pause";journal.status.detail="已暂停普通IPv4代理；Claude规则仍经所选出口，IPv6继续阻断。";try journal.save()
        case "resume": try resume()
        case "stop","restore": try restore()
        case "block":
            if journal.desired=="captive"{cancelCaptiveIntent()}
            if journal.desired=="preactivation" {try maintainPreactivation();break}
            guard journal.desired != "idle" else{throw ChengluError.message("请先导入出口并建立防护会话。")}
            journal.desired="blocked";journal.status.phase="blocked";journal.status.detail="已手动阻断外网。";try journal.save();try NetworkSystem.loadFirewall(&journal,tunnel:nil);try closeConnections();try NetworkSystem.clearExistingStates()
        case "timezone":
            guard let zone=req["zone"] as? String,TimeZone(identifier:zone) != nil,zone.range(of:#"^[A-Za-z0-9_+/-]+$"#,options:.regularExpression) != nil else{throw ChengluError.message("时区标识无效。")}
            if journal.originalTimezone==nil {
                let before=try SystemCommand.checked("/usr/sbin/systemsetup",["-gettimezone"])
                let original=before.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"Time Zone: ",with:"")
                guard TimeZone(identifier:original) != nil else{throw ChengluError.message("无法保存当前系统时区，未执行修改。")}
                journal.originalTimezone=original
            };journal.ownerUID=owner;journal.appliedTimezone=zone;try journal.save();_ = try SystemCommand.checked("/usr/sbin/systemsetup",["-settimezone",zone])
            let readback=try SystemCommand.checked("/usr/sbin/systemsetup",["-gettimezone"])
            guard readback.trimmingCharacters(in:.whitespacesAndNewlines).hasSuffix(": "+zone) else{throw ChengluError.message("系统时区修改未通过读回，请检查系统自动时区设置。")}
        case "timezone-restore": try restoreTimezone()
        default: throw ChengluError.message("不支持的防护操作。")
        }
        return statusObject()
    }
    private func screeningOwnedPIDs()throws->Set<Int32> {
        guard screeningProcess != nil else{return []}
        let rows=try SystemCommand.checked("/bin/ps",["-axo","pid=,uid=,gid=,comm="],timeout:2)
        return Set(rows.components(separatedBy:.newlines).compactMap{line in
            let fields=line.split(maxSplits:3,whereSeparator:{$0.isWhitespace})
            guard fields.count==4,fields[1]=="0",fields[2]==String(PFPolicy.screeningGID),fields[3]==GuardPaths.engine.path else{return nil};return Int32(fields[0])
        })
    }
    private func beginScreening(_ req:[String:Any])throws {
        guard screeningProcess==nil,(["preactivation","blocked"].contains(journal.desired) || (journal.desired=="protected" && journal.status.phase=="blocked")),let jobID=req["jobID"] as? String,let raw=req["provider"],let profile=req["profileID"] as? String,UUID(uuidString:profile) != nil,let digest=req["sourceDigest"] as? String,digest.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else{throw ChengluError.message("先进入开通前阻断或手动阻断，再进行保护态筛选。")}
        guard let target=ScreeningTarget(rawValue:req["target"] as? String ?? "claude"),ScreeningTarget.supported.contains(target) else{throw ChengluError.message("检测目标无效。") }
        let session=try ProtectedScreeningSession(id:jobID,profileID:profile,sourceDigest:digest,target:target)
        var management:ScreeningManagement?
        if let raw=req["management"] {
            let value=try JSONDecoder().decode(ScreeningManagement.self,from:JSONSerialization.data(withJSONObject:raw));try value.validate()
            if let existing=journal.business,existing.deviceID==value.deviceID,existing.publicKeyPEM != value.publicKeyPEM{throw ChengluError.message("官网信誉公钥与已绑定设备不一致。")}
            management=value
        }
        guard screeningSession?.id != session.id else{throw ChengluError.message("探测任务标识已使用，请重新开始。")}
        guard getgrgid(PFPolicy.screeningGID)==nil else{throw ChengluError.message("探测专用进程组已被系统占用。")}
        let groups=try SystemCommand.checked("/bin/ps",["-axo","gid="],timeout:2)
        guard !groups.split(whereSeparator:{$0.isWhitespace}).contains(String(PFPolicy.screeningGID)[...]) else{throw ChengluError.message("上一次探测尚未退出，请稍后重试。")}
        let input=try NodeScreeningPolicy.rawNodes(JSONSerialization.data(withJSONObject:raw))
        var nodes=[[String:Any]](),excluded=[NodeScreeningResult](),seen=Set<String>()
        for node in input {
            let id=try NodeScreeningPolicy.identity(node);guard seen.insert(id).inserted else{continue}
            do{nodes.append(try NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":[node]]))[0])}
            catch{excluded.append(NodeScreeningResult(id:id,name:String((node["name"] as? String ?? "未命名线路").prefix(100)),verdict:.excluded,reason:"节点协议或安全参数不受支持，未发起连接。",ipv4:nil,country:nil,latencies:[],httpStatus:nil))}
        }
        // Only this accepted start owns cleanup. A rejected second start must
        // never terminate the existing worker, even if it repeats its job ID.
        screeningSession=session
        do {
        if journal.desired != "preactivation" {
            journal.desired="blocked";journal.options.pauseUntil=nil
            journal.status.phase="blocked";journal.status.detail="保护态检测中；完成后请手动连接所选出口。";try journal.save()
        }
        let resolved=try resolveWhileBlocked(nodes)
        try GuardPaths.ensureRootDirectory(ProtectedScreeningWorker.folder)
        try? fm.removeItem(at:ProtectedScreeningWorker.result)
        let identities=try Dictionary(zip(resolved.0,nodes).map{(try NodeScreeningPolicy.identity($0.0),try NodeScreeningPolicy.identity($0.1))},uniquingKeysWith:{first,_ in first})
        var request:[String:Any]=["target":target.rawValue,"jobID":session.id.uuidString,"nodes":resolved.0,"profileID":profile,"sourceDigest":digest,"identities":identities,"excluded":try JSONSerialization.jsonObject(with:JSONEncoder().encode(excluded))]
        if let management{request["management"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(management))}
        try GuardPaths.write(JSONSerialization.data(withJSONObject:request),to:ProtectedScreeningWorker.input)
        journal.screeningEndpoints=resolved.1;try journal.save();try NetworkSystem.loadFirewall(&journal,tunnel:nil)
        let child=Process();child.executableURL=GuardPaths.helper;child.arguments=["screening-worker"];child.standardOutput=FileHandle.nullDevice;child.standardError=FileHandle.nullDevice;child.standardInput=FileHandle.nullDevice
        try child.run();screeningProcess=child;screeningStarted=Date()
        }catch{let cause=error;try finishScreening();throw cause}
    }
    private func requireScreening(_ request:[String:Any])throws {
        guard let session=screeningSession else{throw ChengluError.message("探测任务不存在或后台已重启，请重新检测。")};try session.require(request["jobID"] as? String)
    }
    private func finishScreening(completed:Bool=false)throws {
        if !completed{screeningSession?.cancel()}
        guard screeningProcess != nil || journal.screeningEndpoints != nil || screeningSession?.cleanupPending==true else{return}
        // Revoke the exception before terminating workers. Crashes cannot open traffic.
        journal.screeningEndpoints=nil;try journal.save();try NetworkSystem.loadFirewall(&journal,tunnel:nil);try NetworkSystem.clearExistingStates()
        if let child=screeningProcess,child.isRunning{child.terminate()}
        let deadline=CaptivePolicy.continuousSeconds()+5
        while CaptivePolicy.continuousSeconds()<deadline {
            if screeningProcess?.isRunning != true,try screeningOwnedPIDs().isEmpty{break}
            Thread.sleep(forTimeInterval:0.1)
        }
        guard screeningProcess?.isRunning != true,try screeningOwnedPIDs().isEmpty else{throw ChengluError.message("探测进程尚未退出，继续保持阻断，请稍后重试取消。")}
        // Also clean request/config files after crashes or cancellation. Keep only
        // the credential-free report needed by screeningStatus().
        if let files=try? fm.contentsOfDirectory(at:ProtectedScreeningWorker.folder,includingPropertiesForKeys:nil) {
            for file in files where file.lastPathComponent != ProtectedScreeningWorker.result.lastPathComponent{try fm.removeItem(at:file)}
        }
        screeningProcess=nil;screeningSession?.didCleanup()
    }
    private func screeningStatus()throws->[String:Any] {
        if screeningProcess?.isRunning==true{return ["running":true]}
        try finishScreening(completed:true)
        guard let session=screeningSession,!session.cancelled else{throw ChengluError.message("探测已取消，请重新检测。") }
        guard let data=try? Data(contentsOf:ProtectedScreeningWorker.result),data.count<GuardIPC.maximum,let object=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{return ["running":false,"error":"探测退出或已取消，没有可用报告。"]}
        return try session.validate(object)
    }
    private func admission(_ req:[String:Any],binding:BusinessBinding?,provider:Data,options:inout GuardOptions)throws->ReputationBinding? {
        // Both callers replace this field from a freshly verified configuration
        // via prepareBusiness; no caller-provided managedTrusted flag is used.
        options.clientLicenseExpiresAt=nil
        if binding?.managedTrusted==true{options.reputationExpiresAt=nil;return nil}
        if let value=req["subscriptionPermit"] {
            let permit=try JSONDecoder().decode(SubscriptionPermit.self,from:JSONSerialization.data(withJSONObject:value))
            let entitlement=try permit.verified()
            let names=try NodePolicy.sanitize(provider).compactMap{($0["name"] as? String).map{"节点 / "+$0}}
            guard try LinePolicy.selection(options.selectedLine,names:names) != ConfigFactory.automatic else{throw ChengluError.message("直接使用自带订阅时请固定一条线路；自动优选需完整筛选。")}
            options.clientLicenseExpiresAt=entitlement.license.expiresAt.map{Date(timeIntervalSince1970:$0/1000)}
            options.reputationExpiresAt=nil
            return nil
        }
        guard let raw=req["reputation"],let ip=options.expectedExitIPv4 else{throw ChengluError.message("自带节点需要有效的签名信誉回执。")}
        let context=try JSONDecoder().decode(ReputationBinding.self,from:JSONSerialization.data(withJSONObject:raw))
        let receipt=try context.verified(ip:ip)
        let approved=Set(context.report.results.filter{$0.verdict == .passed && $0.ipv4==ip && $0.latencies.count==3 && $0.httpStatus==200}.map(\.id))
        guard receipt.eligibleForConnection,Date().timeIntervalSince(context.report.measuredAt)<=ReputationRenewalPolicy.lifetime,context.report.measuredAt<=Date(),try NodePolicy.sanitize(provider).allSatisfy({approved.contains(try NodeScreeningPolicy.identity($0))}) else{throw ChengluError.message("自带节点未通过完整准入，未加载连接池。")}
        options.reputationExpiresAt=Date(timeIntervalSince1970:receipt.expiresAt/1000)
        return context
    }
    private func renewReputation(observed:String)throws {
        guard journal.reputationExcludedIP==nil else{throw ChengluError.message("此出口信誉已被排除，请重新筛选。")}
        guard let expected=journal.options.expectedExitIPv4,!ReputationRenewalPolicy.mustBlock(expected:expected,observed:observed,verdict:nil) else{throw ChengluError.message("出口漂移，保持阻断。")}
        guard ReputationRenewalPolicy.due(expiry:journal.options.reputationExpiresAt),Date().timeIntervalSince(lastReputationAttempt)>=300 else{return}
        lastReputationAttempt=Date()
        guard var context=journal.reputation else{reputationPending=true;return}
        let receipt:NodeReputationReceipt
        do{context.receipt=try GuardBusiness.renew(context,ip:expected);receipt=try context.verified(ip:expected)}
        catch{reputationPending=true;return}
        if ReputationRenewalPolicy.mustBlock(expected:expected,observed:observed,verdict:receipt.verdict){journal.reputationExcludedIP=expected;try journal.save();throw ChengluError.message("签名信誉复检明确返回高风险，当前出口已阻断。")}
        guard receipt.eligibleForConnection else{reputationPending=true;return}
        journal.reputation=context;journal.options.reputationExpiresAt=Date(timeIntervalSince1970:receipt.expiresAt/1000);reputationPending=false;try journal.save()
    }
    private func prepareBusiness(_ binding:inout BusinessBinding)throws->(Data,String?) {
        if binding.websiteOrigin != nil,["preactivation","blocked"].contains(journal.status.phase) {
            let envelope=try websiteConfiguration(binding)
            let verified=try ManagedConfig.verify(envelope,publicKeyPEM:binding.publicKeyPEM,deviceID:binding.deviceID,minimumRevision:binding.revision)
            return try GuardBusiness.apply(verified,to:&binding)
        }
        return try GuardBusiness.refresh(&binding)
    }
    private func websiteConfiguration(_ binding:BusinessBinding)throws->SignedEnvelope {
        try binding.validate()
        guard let origin=binding.websiteOrigin else{throw ChengluError.message("官网绑定信息缺失。")}
        let context=ScreeningManagement(origin:origin,publicKeyPEM:binding.publicKeyPEM,deviceID:binding.deviceID,deviceToken:binding.deviceToken)
        try WebsiteBootstrapRequest.validateContext(context)
        return try websiteManagement(origin:origin){ip,interface in
            let request=WebsiteBootstrapRequest(context:context,address:ip,interface:interface)
            try GuardPaths.write(JSONEncoder().encode(request),to:WebsiteBootstrapWorker.input)
            let result=try SystemCommand.run(GuardPaths.helper.path,["website-fetch"],timeout:15)
            guard result.code==0 else{throw ChengluError.message("官网配置获取未完成，防护继续保持阻断。")}
            return try request.envelope(Data(contentsOf:WebsiteBootstrapWorker.output),minimumRevision:binding.revision)
        }
    }
    private func websiteManagement<T>(origin:String,operation:(String,String)throws->T)throws->T {
        guard screeningProcess==nil,["preactivation","blocked"].contains(journal.status.phase),journal.desired != "idle",getgrgid(PFPolicy.managementGID)==nil else{throw ChengluError.message("官网管理引导仅允许开通前阻断或已阻断状态。")}
        let groups=try SystemCommand.checked("/bin/ps",["-axo","gid="],timeout:2)
        guard !groups.split(whereSeparator:{$0.isWhitespace}).contains(String(PFPolicy.managementGID)[...]) else{throw ChengluError.message("官网管理进程组已被占用。")}
        try inspectNetworkConflicts()
        if journal.desired != "preactivation"{journal.desired="blocked";journal.options.pauseUntil=nil;journal.status.phase="blocked";try journal.save()}
        let host=URLComponents(string:origin)!.host!
        let resolved=try resolveWhileBlocked([["name":"website-bootstrap","type":"http","server":host,"port":443]])
        guard let ip=resolved.1.first?.address else{throw ChengluError.message("官网没有可用 IPv4 地址。")}
        let interface=try NetworkSystem.physicalInterface();try WebsiteBootstrapRequest.validateTransport(address:ip,interface:interface)
        guard !(journal.claudeIPv4 ?? []).contains(ip) else{throw ChengluError.message("官网与 Claude 地址重叠，管理通道保持阻断。")}
        try GuardPaths.ensureRootDirectory(WebsiteBootstrapWorker.folder)
        defer{for file in [WebsiteBootstrapWorker.input,WebsiteBootstrapWorker.config,WebsiteBootstrapWorker.output,WebsiteBootstrapWorker.body]{try? fm.removeItem(at:file)}}
        return try ClosedResolution.run(open:{
            self.journal.managementIPv4=[ip];try self.journal.save()
            try NetworkSystem.loadFirewall(&self.journal,tunnel:nil);try NetworkSystem.clearExistingStates()
        },resolve:{try operation(ip,interface)},close:{
            self.journal.managementIPv4=nil;try self.journal.save()
            try NetworkSystem.loadFirewall(&self.journal,tunnel:nil);try NetworkSystem.clearExistingStates()
        })
    }
    private func bindingFromRequest(_ req:[String:Any])throws->BusinessBinding? {
        guard let value=req["business"] else{return nil}
        var b=try JSONDecoder().decode(BusinessBinding.self,from:JSONSerialization.data(withJSONObject:value));try b.validate()
        if let current=journal.business,current.deviceID==b.deviceID {
            guard current.publicKeyPEM==b.publicKeyPEM else{throw ChengluError.message("配置签名公钥与已绑定服务不一致，请先停止防护并核实后台。")}
            if let pinned=current.websiteOrigin,let requested=b.websiteOrigin,pinned != requested{throw ChengluError.message("官网地址与已绑定服务不一致，请先核实后台。")}
            b.revision=max(b.revision,current.revision)
        }
        return b
    }
    private func collectTraffic()throws {
        if let traffic=try? api("/connections") {
            guard let rawUp=traffic["uploadTotal"] as? NSNumber,let rawDown=traffic["downloadTotal"] as? NSNumber,[rawUp,rawDown].allSatisfy({$0.doubleValue.isFinite && $0.doubleValue>=0 && $0.doubleValue<=Double(TrafficLedger.maximum) && $0.doubleValue.rounded()==$0.doubleValue}) else{throw ChengluError.message("内核流量计数不正确，原账本保留。")}
            let up=rawUp.int64Value,down=rawDown.int64Value,epoch=journal.trafficEpoch ?? "legacy-\(journal.enginePID ?? 0)"
            var next=journal
            next.migrateTraffic()
            if next.usageSession==nil{next.usageSession=UUID().uuidString}
            let delta=try next.trafficLedger!.observe(epoch:epoch,upload:up,download:down,owner:next.ownerUID,session:next.usageSession!,binding:next.business)
            guard next.totalUpload<=TrafficLedger.maximum-delta.0,next.totalDownload<=TrafficLedger.maximum-delta.1 else{throw ChengluError.message("会话流量超出范围，原账本保留。")}
            next.totalUpload+=delta.0;next.totalDownload+=delta.1;next.trafficLedger!.prune()
            try next.save();journal=next
        }
    }
    private func reportBusinessUsage()throws {
        // Durable entries retain the original device/license/date across stop,
        // exit switch and daemon restart. Each acknowledged cursor is saved.
        if journal.trafficLedger==nil{var next=journal;next.migrateTraffic();try next.save();journal=next}
        let pending=journal.trafficLedger?.entries.filter(\.pending) ?? []
        guard !pending.isEmpty else{usageSyncFailed=false;return}
        var currentFailure:Error?
        // One bounded request per patrol. Rotating the queue prevents a revoked
        // historical device from starving another device's valid reports.
        let entry=pending[usageRetryCursor % pending.count];usageRetryCursor=(usageRetryCursor+1)%pending.count
        for entry in [entry] {
            guard var binding=entry.binding else{continue}
            if let current=journal.business,current.deviceID==binding.deviceID,current.publicKeyPEM==binding.publicKeyPEM{binding=current}
            do {
                try GuardBusiness.reportUsage(entry,binding:binding)
                var next=journal;try next.trafficLedger?.acknowledge(entry);try next.save();journal=next
                usageSyncFailed=false
            }catch{usageSyncFailed=true;if binding.deviceID==journal.business?.deviceID{currentFailure=error}}
        }
        if let error=currentFailure{throw error}
    }
    private func refreshBusiness()throws {
        guard var binding=journal.business else{return}
        if coreIsAlive(){try collectTraffic()}
        try reportBusinessUsage()
        let (provider,newExpected)=try GuardBusiness.refresh(&binding)
        if let current=journal.options.expectedExitIPv4,!current.isEmpty,let newExpected,!newExpected.isEmpty,current != newExpected {throw ChengluError.message("后台预期出口IP已改变，请手动停止并重新选择出口。")}
        let expected=journal.options.expectedExitIPv4?.isEmpty==false ? journal.options.expectedExitIPv4 : newExpected
        // Resolve under the current protected DNS, then update only this exit.
        let input=try NodePolicy.sanitize(provider)
        let (nodes,endpoints)=try NetworkSystem.resolveNodes(input)
        let data=try JSONSerialization.data(withJSONObject:["proxies":nodes],options:[.sortedKeys,.withoutEscapingSlashes])
        let old=try journal.nodesJSON.map{try JSONSerialization.data(withJSONObject:JSONSerialization.jsonObject(with:$0),options:[.sortedKeys,.withoutEscapingSlashes])}
        if coreIsAlive(){try collectTraffic()}
        if data != old || expected != journal.options.expectedExitIPv4 {
            try NetworkSystem.loadFirewall(&journal,tunnel:nil);try closeConnections();try NetworkSystem.clearExistingStates();try stopCore()
            journal.business=binding;journal.nodesJSON=data;journal.endpoints=endpoints;journal.options.expectedExitIPv4=expected
            journal.selectedNode=try LinePolicy.restoredSelection(selected:journal.selectedNode,preferred:journal.preferredNode,recorded:journal.options.selectedLine,names:nodeNames());journal.options.selectedLine=journal.selectedNode;journal.preferredNode=journal.selectedNode==ConfigFactory.automatic ? nil : journal.selectedNode
            try journal.save();try NetworkSystem.loadFirewall(&journal,tunnel:nil);try startCore()
        }
        journal.business=binding
        try journal.save()
    }
    private func preactivationStatus()throws {
        journal.status.phase="preactivation";journal.status.mode="preactivation"
        journal.status.detail="开通前阻断已启用：只保留回环和IPv4局域网，公网IPv4及非回环IPv6保持阻断。"
        journal.status.exitIPv4=nil;journal.status.tunnel=nil;journal.status.endpointCount=0
        journal.status.checkedAt=Date();lastHealth=Date();try journal.save()
    }
    private func maintainPreactivation()throws {
        try NetworkSystem.firewallPreflight(ownActive:true)
        if try !NetworkSystem.firewallMatches(journal) {
            try NetworkSystem.loadFirewall(&journal,tunnel:nil);try NetworkSystem.clearExistingStates()
        }else{journal.status.firewallLoaded=true;journal.status.ipv6Blocked=true}
        try preactivationStatus()
    }
    private func startPreactivation(uid:UInt32)throws {
        if journal.desired=="preactivation" {try maintainPreactivation();return}
        guard journal.desired=="idle" else{throw ChengluError.message("请先停止当前防护会话，再开启开通前阻断。")}
        try NetworkSystem.proxyPreflight();try NetworkSystem.firewallPreflight(ownActive:false)
        let originalTimezone=journal.originalTimezone,appliedTimezone=journal.appliedTimezone
        journal.migrateTraffic();let ledger=journal.trafficLedger
        journal=GuardJournal();journal.trafficLedger=ledger;journal.originalTimezone=originalTimezone;journal.appliedTimezone=appliedTimezone
        journal.ownerUID=uid;journal.desired="preactivation";journal.status.installed=true;journal.status.owner=uid
        journal.options.allowLAN=true;journal.options.exceptions=[]
        journal.status.phase="starting";journal.status.mode="preactivation";journal.status.since=Date()
        journal.status.detail="正在建立开通前阻断。";try journal.save()
        try NetworkSystem.loadFirewall(&journal,tunnel:nil);try NetworkSystem.clearExistingStates();try preactivationStatus()
    }
    private func resolveWhileBlocked(_ input:[[String:Any]])throws->([[String:Any]],[GuardEndpoint]) {
        guard journal.desired != "idle" else{throw ChengluError.message("启动解析需要已建立的系统阻断。")}
        try NetworkSystem.loadFirewall(&journal,tunnel:nil);try NetworkSystem.clearExistingStates();try stopCore()
        let desired=journal.desired,endpoints=journal.endpoints,exceptions=journal.options.exceptions
        journal.desired="preactivation";journal.endpoints=[];journal.options.exceptions=[]
        let result:([[String:Any]],[GuardEndpoint])
        do{result=try resolveFromPreactivation(input,interface:NetworkSystem.physicalInterface())}
        catch{journal.desired=desired;journal.endpoints=endpoints;journal.options.exceptions=exceptions;try journal.save();throw error}
        journal.desired=desired;journal.endpoints=endpoints;journal.options.exceptions=exceptions;try journal.save()
        return result
    }
    private func resolveFromPreactivation(_ input:[[String:Any]],interface:String)throws->([[String:Any]],[GuardEndpoint]) {
        if input.allSatisfy({IPv4.isAddress($0["server"] as? String ?? "")}) {return try NetworkSystem.resolveNodes(input)}
        return try ClosedResolution.run(open:{
            try NetworkSystem.loadFirewall(&self.journal,tunnel:nil,bootstrap:true)
            try NetworkSystem.clearExistingStates()
        },resolve:{
            try NetworkSystem.resolveNodes(input,resolver:{ host in
                if IPv4.isAddress(host){return [host]}
                let output=try SystemCommand.run(GuardPaths.helper.path,["bootstrap-resolve",host,interface],timeout:6)
                guard output.code==0 else{throw ChengluError.message("节点启动解析未完成，继续保持阻断。")}
                return try BootstrapResolverPolicy.addresses(Data(output.output.utf8),host:host)
            })
        },close:{
            try NetworkSystem.loadFirewall(&self.journal,tunnel:nil);try NetworkSystem.clearExistingStates()
        })
    }
    private func start(nodes:[[String:Any]],options:GuardOptions,uid:UInt32,business:BusinessBinding?,reputation:ReputationBinding?)throws {
        let fromPreactivation=journal.desired=="preactivation"
        try options.validate();try PortCheck.requireAvailable(options.mixedPort);try PortCheck.requireAvailable(options.controllerPort);try PortCheck.requireAvailable(53,allowPrivileged:true,alsoUDP:true)
        guard !NetworkSystem.interfaceAddresses().contains(where:{$0.0==GuardConfig.tunnel}) else{throw ChengluError.message("防护TUN接口已被占用，请先处理其他客户端或恢复残留。")}
        try inspectNetworkConflicts();let interface=try NetworkSystem.physicalInterface();try NetworkSystem.firewallPreflight(ownActive:fromPreactivation)
        let (resolved,endpoints)=try fromPreactivation ? resolveFromPreactivation(nodes,interface:interface) : NetworkSystem.resolveNodes(nodes)
        let selected=try LinePolicy.selection(options.selectedLine,names:resolved.compactMap{($0["name"] as? String).map{"节点 / "+$0}})
        let savedOriginalTimezone=journal.originalTimezone,savedAppliedTimezone=journal.appliedTimezone
        let savedToken=journal.pfToken,savedBootSession=journal.pfBootSession
        journal.migrateTraffic();let ledger=journal.trafficLedger
        journal=GuardJournal();journal.trafficLedger=ledger;if fromPreactivation{journal.pfToken=savedToken;journal.pfBootSession=savedBootSession};journal.originalTimezone=savedOriginalTimezone;journal.appliedTimezone=savedAppliedTimezone;journal.ownerUID=uid;journal.business=business;journal.reputation=reputation;journal.options=options;journal.endpoints=endpoints;journal.nodesJSON=try JSONSerialization.data(withJSONObject:["proxies":resolved],options:.withoutEscapingSlashes)
        journal.selectedNode=selected;journal.preferredNode=journal.selectedNode==ConfigFactory.automatic ? nil : journal.selectedNode
        journal.desired="protected";journal.status.installed=true;journal.status.owner=uid;journal.status.phase="starting";journal.status.physicalInterface=interface;journal.status.label=options.label;journal.status.since=Date();journal.status.mixedPort=options.mixedPort;journal.status.controllerPort=options.controllerPort;journal.status.endpointCount=endpoints.count
        try journal.save()
        do {try NetworkSystem.loadFirewall(&journal,tunnel:nil);try NetworkSystem.clearExistingStates();try startCore();try NetworkSystem.captureAndApplyDNS(&journal);journal.status.dnsApplied=true;try checkHealth()}
        catch {journal.status.phase="blocked";journal.status.detail=error.localizedDescription;try? NetworkSystem.loadFirewall(&journal,tunnel:nil);try? journal.save();throw error}
    }
    private func coreConfig(paused:Bool)throws->Data {
        guard let data=journal.nodesJSON,let root=try JSONSerialization.jsonObject(with:data) as? [String:Any],let nodes=root["proxies"] as? [[String:Any]],let interface=journal.status.physicalInterface else{throw ChengluError.message("持久连接配置缺失。")}
        var options=journal.options;options.selectedLine=journal.preferredNode ?? journal.selectedNode
        return try GuardConfig.make(nodes:nodes,endpoints:journal.endpoints,options:options,secret:journal.secret,interface:interface,paused:paused,captiveResolvers:journal.desired=="captive" ? journal.captiveResolvers ?? [] : [],claudeIPv4:journal.claudeIPv4 ?? [],continuingSession:true)
    }
    private var configURL:URL {GuardPaths.runtime.appendingPathComponent("guard.json")}
    private func restartCore()throws {
        try ProtectedCoreRestart.run(
            block:{try NetworkSystem.loadFirewall(&self.journal,tunnel:nil)},
            closeConnections:{try self.closeConnections()},
            clearStates:{try NetworkSystem.clearExistingStates()},
            stop:{try self.stopCore()},
            interface:{try NetworkSystem.physicalInterface()},
            persist:{current in self.journal.status.physicalInterface=current;try self.journal.save()},
            start:{try self.startCore()})
    }
    private func startCore()throws {
        // All launches, including automatic recovery and blocked exit switches,
        // resolve the physical interface afresh before writing the core config.
        journal.selectedNode=try LinePolicy.restoredSelection(selected:journal.selectedNode,preferred:journal.preferredNode,recorded:journal.options.selectedLine,names:nodeNames());journal.options.selectedLine=journal.selectedNode;journal.preferredNode=journal.selectedNode==ConfigFactory.automatic ? nil : journal.selectedNode
        journal.status.physicalInterface=try NetworkSystem.physicalInterface();try journal.save()

        try GuardPaths.write(coreConfig(paused:["paused","captive"].contains(journal.desired)),to:configURL)
        let validation=try SystemCommand.run(GuardPaths.engine.path,["-t","-d",GuardPaths.runtime.path,"-f",configURL.path])
        guard validation.code==0 else{throw ChengluError.message("系统防护配置未通过内核校验。")}
        let p=Process();p.executableURL=GuardPaths.helper;p.arguments=["core-launch"];p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice;p.standardInput=FileHandle.nullDevice
        p.environment=["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","HOME":"/var/root"]
        journal.migrateTraffic();journal.trafficEpoch=UUID().uuidString;try journal.save()
        try p.run();process=p;journal.enginePID=p.processIdentifier;try journal.save()
        var ready=false
        for _ in 0..<60 {if !p.isRunning{break};if (try? api("/version")) != nil,NetworkSystem.interfaceAddresses().contains(where:{$0.0==GuardConfig.tunnel}){ready=true;break};Thread.sleep(forTimeInterval:0.1)}
        guard ready else{throw ChengluError.message("TUN内核启动失败，防火墙继续阻断。请使用恢复工具或检查冲突。")}
        journal.status.tunnel=GuardConfig.tunnel;journal.status.generation=UUID().uuidString
        // Do not silently reset a fixed line to automatic after a core restart.
        if let automatic=journal.automaticNode,nodeNames().contains(automatic){_ = try api("/proxies/"+segment(ConfigFactory.automatic),method:"PUT",body:["name":automatic])}
        if ([ConfigFactory.automatic]+nodeNames()).contains(journal.selectedNode){_ = try api("/proxies/"+segment(ConfigFactory.choice),method:"PUT",body:["name":journal.selectedNode])}
    }
    private func coreIsAlive()->Bool {
        guard let pid=journal.enginePID,kill(pid,0)==0 else{return false}
        return NativeProcessIdentity.executablePath(pid)==GuardPaths.engine.path
    }
    private func stopCore()throws {
        if coreIsAlive(){try collectTraffic()}
        guard let pid=journal.enginePID else{return}
        if coreIsAlive(){kill(pid,SIGTERM);for _ in 0..<50{if !coreIsAlive(){break};Thread.sleep(forTimeInterval:0.1)};if coreIsAlive(){kill(pid,SIGKILL);Thread.sleep(forTimeInterval:0.1)};guard !coreIsAlive() else{throw ChengluError.message("内核未能停止，未撤掉防火墙。")}}
        process=nil;journal.enginePID=nil;journal.status.tunnel=nil;try journal.save()
    }
    private func api(_ path:String,method:String="GET",body:[String:Any]?=nil,query:[URLQueryItem]=[])throws->[String:Any] {
        var components=URLComponents(string:"http://127.0.0.1:\(journal.options.controllerPort)"+path)!
        if !query.isEmpty{components.queryItems=query}
        var request=URLRequest(url:components.url!);request.httpMethod=method;request.timeoutInterval=8;request.setValue("Bearer "+journal.secret,forHTTPHeaderField:"Authorization")
        if let body{request.httpBody=try JSONSerialization.data(withJSONObject:body,options:.withoutEscapingSlashes);request.setValue("application/json",forHTTPHeaderField:"Content-Type")}
        let config=URLSessionConfiguration.ephemeral;config.connectionProxyDictionary=["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0];config.timeoutIntervalForRequest=8
        let session=URLSession(configuration:config);defer{session.invalidateAndCancel()};let semaphore=DispatchSemaphore(value:0)
        var output:Data?;var response:URLResponse?;var error:Error?
        session.dataTask(with:request){data,r,e in output=data;response=r;error=e;semaphore.signal()}.resume()
        guard semaphore.wait(timeout:.now()+10) == .success,error==nil,let http=response as? HTTPURLResponse,(200...299).contains(http.statusCode) else{throw ChengluError.message("防护内核通信失败。")}
        guard let data=output,!data.isEmpty else{return [:]};return (try JSONSerialization.jsonObject(with:data) as? [String:Any]) ?? [:]
    }
    private func segment(_ value:String)->String{value.addingPercentEncoding(withAllowedCharacters:.urlPathAllowed.subtracting(CharacterSet(charactersIn:"/?#%")))!}
    private func nodeNames()->[String] {guard let data=journal.nodesJSON,let root=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let nodes=root["proxies"] as? [[String:Any]] else{return []};return nodes.compactMap{($0["name"] as? String).map{"节点 / "+$0}}}
    private func engineBridge(_ request:[String:Any])throws->[String:Any] {
        let path=request["path"] as? String ?? "";let method=request["method"] as? String ?? "GET"
        if path=="/providers/proxies/user",method=="GET" {let all=try api("/proxies")["proxies"] as? [String:Any] ?? [:];return ["proxies":nodeNames().compactMap{all[$0] as? [String:Any]}]}
        if ["/version","/connections"].contains(path),method=="GET" {return try api(path)}
        if path=="/connections",method=="DELETE" {return try api(path,method:method)}
        let permitted=[ConfigFactory.choice,ConfigFactory.automatic]+nodeNames()
        if method=="GET",permitted.contains(where:{path=="/proxies/"+segment($0)}) {return try api(path)}
        if path=="/proxies/"+segment(ConfigFactory.choice),method=="PUT",let body=request["body"] as? [String:Any],let name=body["name"] as? String,([ConfigFactory.automatic]+nodeNames()).contains(name) {
            guard ["protected","paused"].contains(journal.desired) else{throw ChengluError.message("当前状态不允许选线，请先恢复防护。")}
            journal.status.phase="transitioning";journal.status.exitIPv4=nil;journal.status.generation=UUID().uuidString;try journal.save()
            do {
                try NetworkSystem.loadFirewall(&journal,tunnel:nil);try closeConnections();try NetworkSystem.clearExistingStates()
                let result=try api(path,method:method,body:["name":name]);journal.selectedNode=name;journal.options.selectedLine=name;journal.preferredNode=name==ConfigFactory.automatic ? nil : name;fallbackCursor=0;try journal.save();try checkHealth();return result
            }catch{journal.status.phase="blocked";journal.status.detail=error.localizedDescription;try? journal.save();throw error}
        }
        if method=="GET",nodeNames().contains(where:{path=="/proxies/"+segment($0)+"/delay"}) {return try api(path,query:[URLQueryItem(name:"url",value:"https://www.gstatic.com/generate_204"),URLQueryItem(name:"timeout",value:"5000")])}
        throw ChengluError.message("该内核接口不向普通用户进程开放。")
    }
    private func reloadCore(paused:Bool)throws {
        journal.selectedNode=try LinePolicy.restoredSelection(selected:journal.selectedNode,preferred:journal.preferredNode,recorded:journal.options.selectedLine,names:nodeNames());journal.options.selectedLine=journal.selectedNode;journal.preferredNode=journal.selectedNode==ConfigFactory.automatic ? nil : journal.selectedNode
        try GuardPaths.write(coreConfig(paused:paused),to:configURL)
        _ = try api("/configs",method:"PUT",body:["path":configURL.path],query:[URLQueryItem(name:"force",value:"true")])
        if let automatic=journal.automaticNode,nodeNames().contains(automatic){_ = try api("/proxies/"+segment(ConfigFactory.automatic),method:"PUT",body:["name":automatic])}
        if ([ConfigFactory.automatic]+nodeNames()).contains(journal.selectedNode){_ = try api("/proxies/"+segment(ConfigFactory.choice),method:"PUT",body:["name":journal.selectedNode])}
    }
    private func closeConnections()throws{if coreIsAlive(){_ = try api("/connections",method:"DELETE")}}
    // Known domains only, HTTPS DoH through the existing local proxy. Never
    // resolve this cache using host DNS or a direct physical socket.
    private func refreshClaudeAddresses() {
        guard journal.desired=="protected",coreIsAlive(),Date().timeIntervalSince(journal.claudeResolvedAt ?? .distantPast)>600 else{return}
        var addresses=Set(journal.claudeIPv4 ?? [])
        for domain in GuardConfig.claudeDomains {
            if let result=try? SystemCommand.run("/usr/bin/curl",["-q","-4","--silent","--fail","--max-time","2","--max-filesize","16384","--noproxy","","--proxy","http://127.0.0.1:\(journal.options.mixedPort)","-H","Accept: application/dns-json","https://1.1.1.1/dns-query?name="+domain+"&type=A"],timeout:3),result.code==0,let raw=try? JSONSerialization.jsonObject(with:Data(result.output.utf8)) as? [String:Any],let answers=raw["Answer"] as? [[String:Any]] {
                for answer in answers where answer["type"] as? Int==1 {if let ip=answer["data"] as? String,IPv4.isPublicAddress(ip),addresses.count<256{addresses.insert(ip)}}
            }
        }
        journal.claudeIPv4=addresses.sorted();journal.claudeResolvedAt=Date();try? journal.save()
    }
    private func observedExit()throws->String? {
        let response=try SystemCommand.run("/usr/bin/curl",["-q","-4","--silent","--fail","--max-time","4","--noproxy","","--proxy","http://127.0.0.1:\(journal.options.mixedPort)","https://1.1.1.1/cdn-cgi/trace"],timeout:6)
        let ip=response.output.components(separatedBy:.newlines).first(where:{$0.hasPrefix("ip=")}).map{String($0.dropFirst(3))}
        return response.code==0 && ip.map(IPv4.isAddress)==true ? ip : nil
    }
    private func lineFallback()throws->String? {
        guard LinePolicy.permitsAutomaticSwitch(journal.selectedNode) else{return nil}
        let target=ConfigFactory.automatic
        let original=(try api("/proxies/"+segment(target)))["now"] as? String ?? ""
        guard nodeNames().contains(original) else{return nil}
        // A failed exit probe alone could be an IP-check service outage. Require
        // the automatic group's current node to fail independently before changing it.
        let query=[URLQueryItem(name:"url",value:"https://www.gstatic.com/generate_204"),URLQueryItem(name:"timeout",value:"1000")]
        if let check=try? api("/proxies/"+segment(original)+"/delay",query:query),(check["delay"] as? Int ?? 0)>0{return nil}
        let names=nodeNames().filter{$0 != original}
        guard !names.isEmpty else{return nil}
        try NetworkSystem.loadFirewall(&journal,tunnel:nil);try closeConnections();try NetworkSystem.clearExistingStates()
        // Bounded work per patrol; later patrols rotate through the remaining
        // nodes of this one exit. No DIRECT, global group, or other profile.
        for _ in 0..<min(3,names.count) {
            let name=names[fallbackCursor % names.count];fallbackCursor+=1
            guard let probe=try? api("/proxies/"+segment(name)+"/delay",query:query),(probe["delay"] as? Int ?? 0)>0 else{continue}
            _ = try api("/proxies/"+segment(target),method:"PUT",body:["name":name])
            if let ip=try observedExit(),LinePolicy.acceptsExit(expected:journal.options.expectedExitIPv4,observed:ip) {
                journal.automaticNode=name;journal.lastAutomaticSwitch=Date();journal.status.generation=UUID().uuidString;try journal.save();return ip
            }
            try closeConnections()
        }
        _ = try api("/proxies/"+segment(target),method:"PUT",body:["name":original]);return nil
    }
    private func optimizeAutomaticLine()throws {
        guard LinePolicy.permitsAutomaticSwitch(journal.selectedNode),journal.status.phase=="protected",Date().timeIntervalSince(journal.lastAutomaticSwitch ?? journal.status.since ?? Date())>=180 else{return}
        let original=(try api("/proxies/"+segment(ConfigFactory.automatic)))["now"] as? String ?? "",names=nodeNames().filter{$0 != original}
        guard !names.isEmpty else{return}
        let query=[URLQueryItem(name:"url",value:"https://www.gstatic.com/generate_204"),URLQueryItem(name:"timeout",value:"1000")]
        let candidate=names[fallbackCursor % names.count];fallbackCursor+=1
        guard let current=try? api("/proxies/"+segment(original)+"/delay",query:query)["delay"] as? Int,current>0,let better=try? api("/proxies/"+segment(candidate)+"/delay",query:query)["delay"] as? Int,LinePolicy.improvesAutomatic(current:current,candidate:better,lastSwitch:journal.lastAutomaticSwitch ?? journal.status.since ?? Date(),now:Date()) else{return}
        try NetworkSystem.loadFirewall(&journal,tunnel:nil);try closeConnections();try NetworkSystem.clearExistingStates()
        _ = try api("/proxies/"+segment(ConfigFactory.automatic),method:"PUT",body:["name":candidate])
        if let ip=try observedExit(),ip==journal.options.expectedExitIPv4 {
            journal.automaticNode=candidate;journal.lastAutomaticSwitch=Date();journal.status.generation=UUID().uuidString;try journal.save()
        }else{try closeConnections();_ = try api("/proxies/"+segment(ConfigFactory.automatic),method:"PUT",body:["name":original])}
    }
    private func closeAfterFailure(_ error:Error) {
        let wasCaptive=journal.desired=="captive" || journal.status.mode=="wifi-login"
        if journal.desired=="captive"{cancelCaptiveIntent()}
        if journal.status.phase != "blocked" {journal.status.generation=UUID().uuidString}
        journal.status.phase="blocked";journal.status.detail=error.localizedDescription
        var confirmed=true
        do{try NetworkSystem.loadFirewall(&journal,tunnel:nil)}catch{confirmed=false}
        do{try closeConnections()}catch{confirmed=false}
        do{try NetworkSystem.clearExistingStates()}catch{confirmed=false}
        if wasCaptive {do{try stopCore()}catch{confirmed=false}}
        if !confirmed{journal.status.firewallLoaded=false;journal.status.ipv6Blocked=false;journal.status.detail += " 阻断或旧连接清理未完全确认，请使用独立恢复工具。"}
        try? journal.save()
    }
    private func checkHealth()throws {
        if let expiry=journal.options.clientLicenseExpiresAt,expiry<=Date(){throw ChengluError.message("客户端授权已过期，固定线路保持阻断，请续期后手动重连。")}
        try inspectNetworkConflicts()
        if let binding=journal.business {guard let expiry=binding.expiresAt,expiry>Date() else{throw ChengluError.message("设备签名配置已过期，保持阻断直到后台重新验证。")}}
        let observed=try observedExit()
        let ip=try observed ?? lineFallback()
        guard let ip else{throw ChengluError.message(LinePolicy.permitsAutomaticSwitch(journal.selectedNode) ? "出口 IPv4 核验未完成，保持阻断；自动模式仅尝试同一出口的已准入线路。" : "固定线路的出口 IPv4 核验未完成，保持阻断且不自动换线。请重试或手动选择其他已准入线路。")}
        if let expected=journal.options.expectedExitIPv4,!expected.isEmpty,expected != ip {throw ChengluError.message("实际IPv4出口与锁定出口不一致，保持阻断。")}
        if journal.options.expectedExitIPv4?.isEmpty != false{journal.options.expectedExitIPv4=ip}
        try renewReputation(observed:ip)
        refreshClaudeAddresses()
        let paused=journal.desired=="paused"
        try NetworkSystem.loadFirewall(&journal,tunnel:GuardConfig.tunnel,paused:paused)
        journal.status.phase=paused ? "paused" : "protected";journal.status.mode=paused ? "selective-pause" : "protected"
        journal.status.detail=paused ? "普通IPv4流量暂停代理；Claude规则仍经代理，IPv6继续阻断。" : "系统防护规则和IPv4代理出口已就绪。"
        if reputationPending{journal.status.detail += " IP 信誉续期暂未确认；固定出口未变，后台继续重试。"}
        if !LinePolicy.permitsAutomaticSwitch(journal.selectedNode){journal.status.detail += " 当前线路已固定，不自动切换。"}
        journal.status.exitIPv4=ip;journal.status.checkedAt=Date();journal.failures=0;try journal.save();lastHealth=Date()
    }
    private func cancelCaptiveIntent() {
        journal.desired="protected";journal.captiveResolvers=nil;journal.captiveNetwork=nil
        journal.options.pauseUntil=nil;captiveDeadline=nil
    }
    private func beginCaptive()throws {
        guard ["protected","blocked"].contains(journal.desired),journal.nodesJSON != nil,!journal.endpoints.isEmpty else{throw ChengluError.message("认证Wi-Fi需要已有出口会话，请先选择出口并连接。")}
        if let binding=journal.business {guard (binding.expiresAt ?? .distantPast)>Date() else{throw ChengluError.message("设备配置已到期，不能开启认证暂停。")}}
        refreshClaudeAddresses()
        // Withdraw all direct paths before changing DNS or restarting TUN.
        try NetworkSystem.loadFirewall(&journal,tunnel:nil);try closeConnections();try NetworkSystem.clearExistingStates();try stopCore()
        try NetworkSystem.restoreDNS(journal);journal.status.dnsApplied=false;try journal.save()
        let interface=try NetworkSystem.physicalInterface(),network=try NetworkSystem.networkIdentity()
        let resolvers=try NetworkSystem.effectiveIPv4Resolvers()
        journal.desired="captive";journal.captiveResolvers=resolvers;journal.captiveNetwork=network
        journal.options.pauseUntil=Date().addingTimeInterval(CaptivePolicy.duration)
        captiveDeadline=CaptivePolicy.continuousSeconds()+CaptivePolicy.duration;captiveLastProbe=CaptivePolicy.continuousSeconds()
        journal.status.phase="transitioning";journal.status.mode="wifi-login";journal.status.exitIPv4=nil;journal.status.physicalInterface=interface
        journal.status.generation=UUID().uuidString;try journal.save()
        try startCore();try NetworkSystem.captureAndApplyDNS(&journal)
        guard try NetworkSystem.networkIdentity()==network else{throw ChengluError.message("认证准备期间网络发生变化，已取消临时联网。")}
        try NetworkSystem.loadFirewall(&journal,tunnel:GuardConfig.tunnel,paused:true,captiveResolvers:resolvers)
        journal.status.phase="paused";journal.status.mode="wifi-login"
        journal.status.detail="认证Wi-Fi暂停：普通IPv4与当前网络DNS可直连，网站可见真实IPv4；Claude规则仍经代理，IPv6阻断。最长10分钟，线路恢复、换网或后台重启即结束。"
        try journal.save()
    }
    private func patrolCaptive()throws {
        let now=CaptivePolicy.continuousSeconds()
        if CaptivePolicy.expired(until:journal.options.pauseUntil,deadline:captiveDeadline,now:Date(),continuousNow:now) {try resume();return}
        guard coreIsAlive() else{throw ChengluError.message("认证期间内核退出，临时联网已结束。")}
        guard try NetworkSystem.networkIdentity()==journal.captiveNetwork else{try resume();return}
        if let binding=journal.business,(binding.expiresAt ?? .distantPast)<=Date(){throw ChengluError.message("设备配置已到期，认证暂停结束并保持阻断。")}
        guard try NetworkSystem.firewallMatches(journal) else{throw ChengluError.message("认证期间防护规则发生变化，临时联网已结束。")}
        if now-captiveLastProbe>=10 {
            captiveLastProbe=now
            if let _=try observedExit(){try resume()}
        }
    }
    private func resume()throws {
        guard journal.desired != "idle",journal.desired != "preactivation",journal.nodesJSON != nil else{throw ChengluError.message("尚未建立出口会话，请添加出口并开始连接；关闭开通前阻断需要管理员授权恢复网络。")}
        cancelCaptiveIntent();journal.status.generation=UUID().uuidString;journal.status.phase="transitioning";try journal.save()
        try restartCore()
        try NetworkSystem.captureAndApplyDNS(&journal)
        try refreshBusiness();try checkHealth()
    }
    private func restoreTimezone()throws {
        guard let original=journal.originalTimezone,let applied=journal.appliedTimezone else{return}
        let current=try SystemCommand.checked("/usr/sbin/systemsetup",["-gettimezone"])
        if current.trimmingCharacters(in:.whitespacesAndNewlines).hasSuffix(applied){_ = try SystemCommand.checked("/usr/sbin/systemsetup",["-settimezone",original])}
        journal.originalTimezone=nil;journal.appliedTimezone=nil;try journal.save()
    }
    private func restore()throws {
        try finishScreening()
        if journal.desired=="idle" {try restoreTimezone();return}
        journal.status.phase="restoring";journal.status.detail="正在恢复DNS和本实例防护规则。";try journal.save()
        // Keep PF in place until DNS, own engine/routes and timezone are restored.
        try NetworkSystem.restoreDNS(journal);journal.status.dnsApplied=false;try journal.save()
        try stopCore();try? reportBusinessUsage();try restoreTimezone();try NetworkSystem.clearExistingStates();try NetworkSystem.releaseFirewall(&journal)
        let owner=journal.ownerUID,ledger=journal.trafficLedger;journal=GuardJournal();journal.trafficLedger=ledger;journal.ownerUID=owner;journal.status.installed=true;try journal.save()
        try? fm.removeItem(at:configURL)
    }
    private func recoverStartup() {
        journal.screeningEndpoints=nil;journal.managementIPv4=nil;try? journal.save()
        try? fm.removeItem(at:WebsiteBootstrapWorker.folder)
        guard journal.desired != "idle" else{return}
        do {journal.status.phase="recovering";journal.status.detail="后台已重启，先恢复阻断再检查连接。";try journal.save()
            try NetworkSystem.firewallPreflight(ownActive:true,expectedEnginePID:journal.enginePID);try NetworkSystem.loadFirewall(&journal,tunnel:nil);try NetworkSystem.clearExistingStates()
            if journal.desired=="captive" || (journal.status.mode=="wifi-login" && journal.desired != "blocked") {try resume();return}
            if journal.desired=="preactivation" {try preactivationStatus();return}
            if !coreIsAlive(){journal.enginePID=nil;journal.status.physicalInterface=try NetworkSystem.physicalInterface();try startCore()}
            try NetworkSystem.captureAndApplyDNS(&journal);journal.status.dnsApplied=true;try refreshBusiness()
            if journal.desired != "blocked" {if let until=journal.options.pauseUntil,until<=Date(){try resume()}else{try checkHealth()}}
        }catch{closeAfterFailure(error)}
    }
    private func tick() {
        if screeningProcess != nil {do{if screeningProcess?.isRunning != true{try finishScreening(completed:true)}else if Date().timeIntervalSince(screeningStarted)>2100{try finishScreening()}}catch{closeAfterFailure(error)}}
        if journal.desired=="idle" {if Date().timeIntervalSince(lastUsageRetry)>=30{lastUsageRetry=Date();try? reportBusinessUsage()};return}
        do {
            try inspectNetworkConflicts()
            _ = try firewallWatchdog.inspect(desired:journal.desired,now:CaptivePolicy.continuousSeconds()) {
                try NetworkSystem.firewallPreflight(ownActive:true,expectedEnginePID:journal.enginePID)
                return try NetworkSystem.firewallMatches(journal)
            }
                if Date().timeIntervalSince(lastUsageRetry)>=30{lastUsageRetry=Date();try reportBusinessUsage()}
            if journal.desired=="captive" {try collectTraffic();try patrolCaptive();return}
            if journal.desired=="preactivation" {if Date().timeIntervalSince(lastHealth)>=30{try maintainPreactivation()};return}
            if journal.desired != "blocked",let until=journal.options.pauseUntil,until<=Date(){try resume()}
            guard coreIsAlive() else {
                journal.status.phase="blocked";journal.status.detail="内核退出，保留系统阻断并尝试恢复。";try NetworkSystem.loadFirewall(&journal,tunnel:nil);try NetworkSystem.clearExistingStates();journal.enginePID=nil;try journal.save();if journal.desired != "blocked" {try startCore();try NetworkSystem.captureAndApplyDNS(&journal);try checkHealth()};return
            }
            try collectTraffic()
            if Date().timeIntervalSince(lastHealth)>=60,journal.desired != "blocked" {
                try NetworkSystem.firewallPreflight(ownActive:true,expectedEnginePID:journal.enginePID);try refreshBusiness()
                let interface=try NetworkSystem.physicalInterface()
                if interface != journal.status.physicalInterface {try restartCore()}
                try NetworkSystem.captureAndApplyDNS(&journal);try optimizeAutomaticLine();try checkHealth()
            }
            if Date().timeIntervalSince(lastPersist)>=30 {try journal.save();lastPersist=Date()}
        }catch {journal.failures+=1;lastHealth=Date().addingTimeInterval(-30);closeAfterFailure(error)}
    }
    private func physicalIPv6Available()->Bool? {
        guard let interface=journal.status.physicalInterface else{return nil}
        let addresses=NetworkSystem.interfaceAddresses().filter{$0.0==interface}
        guard !addresses.isEmpty else{return nil}
        return addresses.contains{SecurityCheckEvidence.globalIPv6($0.1)}
    }
    private func doctor()throws->[String:Any] {
        let root=try? SystemCommand.checked("/sbin/pfctl",["-sr"])
        let rules=try? SystemCommand.checked("/sbin/pfctl",["-a",PFPolicy.anchor,"-sr"])
        let info=try? SystemCommand.checked("/sbin/pfctl",["-s","info"])
        let dns=try? NetworkSystem.dnsConfigurations()
        var result:[String:Any]=["status":statusObject(),"uid":getuid(),"coreAlive":coreIsAlive(),"pfReadable":info != nil && root != nil,"pfEnabled":info?.contains("Status: Enabled")==true,"anchorReachable":root?.contains("anchor \"com.apple/*\"")==true,"ipv6RulePresent":rules?.contains("chenglu_ipv6")==true,"failClosedRulePresent":rules?.contains("chenglu_fail_closed")==true,"dnsLoopback":dns?.isEmpty==false && dns?.values.allSatisfy{($0["ServerAddresses"] as? [String])==["127.0.0.1"]}==true,"tunnelPresent":NetworkSystem.interfaceAddresses().contains{$0.0==GuardConfig.tunnel},"totalUpload":journal.totalUpload,"totalDownload":journal.totalDownload,"runtimeLeakTest":"not_run","managed":journal.business != nil,"managedRevision":journal.business?.revision ?? 0,"managedConfigValid":(journal.business?.expiresAt ?? .distantPast)>Date(),"expectedExitConfigured":journal.options.expectedExitIPv4?.isEmpty==false]
        if let matches=try? NetworkSystem.firewallMatches(journal){result["ruleSetMatches"]=matches}
        if let available=physicalIPv6Available(){result["physicalIPv6Available"]=available}
        return result
    }
}
