import Foundation

enum ProtectionBridge {
    static func request(_ value:[String:Any])async throws->[String:Any] {try await Task.detached(priority:.userInitiated){try GuardIPC.request(value)}.value}
    static func status()async throws->GuardStatus {let object=try await request(["action":"status"]);return try JSONDecoder().decode(GuardStatus.self,from:JSONSerialization.data(withJSONObject:object))}
    @discardableResult static func authorize(_ arguments:[String],action:String?=nil)async throws->String {
        let script="""
        on run argv
          set reason to item 1 of argv
          set cmd to quoted form of item 2 of argv
          repeat with arg in items 3 thru -1 of argv
            set cmd to cmd & " " & quoted form of arg
          end repeat
          return do shell script cmd with administrator privileges with prompt reason
        end run
        """
        let result=try await Runner.run("/usr/bin/osascript",["-e",script,AuthorizationPurpose.text(arguments.first ?? "",action:action),Paths.helper.path]+arguments,timeout:180)
        guard result.status==0 else {
            if result.output.contains("-128"){throw ChengluError.message("已取消管理员授权，未完成防护状态变更。")}
            throw ChengluError.message(String(result.output.trimmingCharacters(in:.whitespacesAndNewlines).prefix(500)))
        }
        return result.output
    }
    static func install()async throws {try await authorize(["install-guard",String(getuid())])}
    static func ensureInstalled()async throws {
        let identity=try await Task.detached{try ServiceComponentIdentity(helperURL:Paths.helper,engineURL:Paths.engine)}.value
        let status=try? await request(["action":"status"])
        if try identity.requiresInstall(status) {
            try await install()
            guard try !identity.requiresInstall(try await request(["action":"status"])) else{throw ChengluError.message("后台组件尚未与当前应用一致，请重试安装。")}
        }
    }
    @discardableResult static func control(_ action:String,provider:Data?=nil,options:GuardOptions?=nil,extra:[String:Any]=[:],prepare:Bool=false)async throws->[String:Any] {
        var object=extra;object["action"]=action
        if let provider{object["provider"]=try JSONSerialization.jsonObject(with:provider)}
        if let options{object["options"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(options))}
        return try await RoutineControlClient.run(object,access:{
            guard let access=try? await self.request(["action":"client-control-access"]),access["trusted"] as? Bool==true,access["protocol"] as? Int==1 else{return false}
            if prepare {
                let identity=try await Task.detached{try ServiceComponentIdentity(helperURL:Paths.helper,engineURL:Paths.engine)}.value
                return try !identity.requiresInstall(access["status"] as? [String:Any])
            }
            return true
        },send:{ envelope in
            let result=try await self.request(envelope)
            guard ["start","switch"].contains(action),object["connectionFollowup"] as? Bool==true else{return result}
            return await ConnectionFollowup.runAsync(uid:getuid(),deepCheck:object["automaticDeepCheck"] as? Bool==true,request:{ value in
                if value["action"] as? String=="status"{return try await self.request(value)}
                var payload=value;payload.removeValue(forKey:"uid")
                return try await self.request(["action":"client-control","payload":payload])
            },lookup:{port,ip in
                let result=try await Runner.run("/usr/bin/curl",["--silent","--show-error","--fail","--max-time","12","--max-filesize","65536","--noproxy","","--proxy","http://127.0.0.1:\(port)","https://ipwho.is/?fields=success,ip,timezone.id"],timeout:15)
                guard result.status==0 else{throw ChengluError.message("出口时区查询未完成。")}
                return try ExitTimezone.parseLookup(Data(result.output.utf8),expectedIP:ip)
            })
        },legacy:{try await legacyControl(object,prepare:prepare)})
    }
    private static func legacyControl(_ object:[String:Any],prepare:Bool)async throws->[String:Any] {
        let request=Paths.root.appendingPathComponent("request-"+UUID().uuidString+".json")
        try PrivateFiles.write(JSONSerialization.data(withJSONObject:object,options:.withoutEscapingSlashes),to:request)
        defer{try? FileManager.default.removeItem(at:request)}
        let output=try await authorize([prepare ? "prepare-guard-control":"guard-control",String(getuid()),request.path],action:object["action"] as? String)
        if let line=output.components(separatedBy:.newlines).first(where:{$0.hasPrefix("CHENGLU_FOLLOWUP:")}),let data=Data(base64Encoded:String(line.dropFirst("CHENGLU_FOLLOWUP:".count))),let result=try? JSONSerialization.jsonObject(with:data) as? [String:Any] {return result}
        return [:]
    }
    static func setPreactivation(_ enabled:Bool,progress:@escaping(String)->Void)async throws->GuardStatus {
        try await PreactivationClient.set(enabled,request:{try await request($0)},install:{try await install()},legacyStop:{try await control("stop");return try await status()},progress:progress)
    }
    static func canonicalProvider(_ data:Data)async throws->Data {
        let normalized=try await rawProvider(data)
        let nodes=try NodePolicy.sanitize(normalized)
        return try JSONSerialization.data(withJSONObject:["proxies":nodes],options:.withoutEscapingSlashes)
    }
    static func rawProvider(_ data:Data)async throws->Data {
        if let object=try? JSONSerialization.jsonObject(with:data) as? [String:Any],object["proxies"] != nil {
            return data
        }
        let folder=Paths.runtime.appendingPathComponent("normalize-"+UUID().uuidString)
        try PrivateFiles.directory(folder);defer{try? FileManager.default.removeItem(at:folder)}
        let source=folder.appendingPathComponent("input.yaml"),destination=folder.appendingPathComponent("output.json")
        try PrivateFiles.write(data,to:source)
        // Parse only as the logged-in user, with YAML classes/aliases disabled.
        let ruby="require 'yaml'; require 'json'; value=YAML.safe_load(File.read(ARGV[0]), permitted_classes: [], permitted_symbols: [], aliases: false); raise 'invalid' unless value.is_a?(Hash); File.write(ARGV[1], JSON.generate({'proxies'=>value['proxies']}), perm:0600)"
        let result=try await Runner.run("/usr/bin/ruby",["-e",ruby,source.path,destination.path],timeout:8)
        guard result.status==0 else{throw ChengluError.message("YAML无法安全解析，请导出不含别名的节点列表、JSON配置或分享链接。")}
        return try Data(contentsOf:destination)
    }
}

extension ProtectionBridge {
    static func activateWebsite(_ intent:WebsiteActivationIntent)async throws->WebsiteActivationCredentials {
        try intent.validate()
        let id=UUID().uuidString
        try await control("website-activate",extra:["requestID":id,"activation":try JSONSerialization.jsonObject(with:JSONEncoder().encode(intent))],prepare:true)
        let raw=try await request(["action":"website-activation-result","requestID":id])
        return try intent.verify(JSONSerialization.data(withJSONObject:raw))
    }
    static func websiteConfiguration(authority:WebsiteAuthority,deviceID:String,token:String,revision:Int)async throws->SignedEnvelope {
        guard authority.localTest != true else{throw ChengluError.message("阻断态官网引导需要正式 HTTPS 地址。")}
        let id=UUID().uuidString
        var binding=BusinessBinding(deviceID:deviceID,deviceToken:token,publicKeyPEM:authority.publicKeyPEM,exitID:"configuration",revision:revision)
        binding.websiteOrigin=authority.origin;try binding.validate()
        try await control("website-config",extra:["requestID":id,"business":try JSONSerialization.jsonObject(with:JSONEncoder().encode(binding))],prepare:true)
        let result=try await request(["action":"website-config-result","requestID":id])
        guard let raw=result["envelope"] else{throw ChengluError.message("官网配置未返回。")}
        let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:JSONSerialization.data(withJSONObject:raw))
        _ = try ManagedConfig.verify(envelope,publicKeyPEM:authority.publicKeyPEM,deviceID:deviceID,minimumRevision:revision)
        return envelope
    }
}
