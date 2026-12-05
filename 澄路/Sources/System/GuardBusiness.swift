import Foundation

enum GuardBusiness {
    private static func request(_ binding:BusinessBinding,path:String,body:[String:Any]?=nil)throws->Data {
        try binding.validate()
        do {
            return try BusinessHTTP.blockingRequest(origin:URL(string:"http://127.0.0.1:19443")!,path:"/device/"+path,token:binding.deviceToken,body:body)
        }catch {
            throw ChengluError.message("设备授权或配置同步失败，当前出口保持阻断。请检查本机业务服务、到期时间、流量额度和设备绑定。")
        }
    }

    static func reportUsage(_ binding:BusinessBinding,session:String,upload:Int64,download:Int64)throws {
        _ = try request(binding,path:"usage",body:["sessionId":session,"upload":upload,"download":download])
    }
    static func reportUsage(_ entry:TrafficEntry,binding:BusinessBinding)throws {
        var body:[String:Any]=["sessionId":entry.session,"upload":entry.upload,"download":entry.download]
        if let day=entry.day,let license=entry.licenseID{body["day"]=day;body["licenseId"]=license}
        let raw=try request(binding,path:"usage",body:body)
        guard let object=try JSONSerialization.jsonObject(with:raw) as? [String:Any],let receipt=object["receipt"] else{throw ChengluError.message("未收到流量签名回执，记录保留。")}
        let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:JSONSerialization.data(withJSONObject:receipt))
        try UsageReceipt.verify(envelope,entry:entry,keyPEM:binding.publicKeyPEM)
    }
    static func renew(_ context:ReputationBinding,ip:String)throws->SignedEnvelope {
        try JSONDecoder().decode(SignedEnvelope.self,from:request(context.business,path:"screening-reputation",body:["ip":ip,"sourceDigest":context.report.sourceDigest,"reportId":context.report.id.uuidString,"renew":true]))
    }
    static func configuration(_ binding:BusinessBinding)throws->ManagedConfig {
        let raw=try JSONSerialization.jsonObject(with:request(binding,path:"config"))
        let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:JSONSerialization.data(withJSONObject:raw))
        return try ManagedConfig.verify(envelope,publicKeyPEM:binding.publicKeyPEM,deviceID:binding.deviceID,minimumRevision:binding.revision)
    }
    static func refresh(_ binding:inout BusinessBinding)throws->(Data,String?) {
        let verified=try configuration(binding)
        return try apply(verified,to:&binding)
    }
    static func apply(_ verified:ManagedConfig,to binding:inout BusinessBinding)throws->(Data,String?) {
        guard let exit=verified.exits.first(where:{$0.id==binding.exitID}),let provider=verified.providers[exit.id] else{throw ChengluError.message("当前出口已被后台撤销，保持阻断，不自动切换其他出口。")}
        binding.revision=verified.revision;binding.expiresAt=verified.expiresAt;binding.licenseID=verified.licenseID
        if binding.managedTrusted==true,!verified.trustedManagedExit(exit.id){throw ChengluError.message("托管出口资格已改变，请重新验证准入。")};binding.managedTrusted=verified.trustedManagedExit(exit.id)
        if verified.trustedManagedExit(exit.id){return (provider,exit.expectedIPv4)}
        return (try ManagedScreening.filter(provider,binding:binding,expectedIPv4:exit.expectedIPv4),exit.expectedIPv4)
    }
}
