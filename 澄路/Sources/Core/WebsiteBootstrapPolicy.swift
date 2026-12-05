import Foundation

/// Only the configured authority's signed device configuration may use this
/// temporary system-identity exception. No URL, path or HTTP method is supplied.
struct WebsiteBootstrapRequest:Codable {
    let context:ScreeningManagement
    let address:String
    let interface:String
    static let maximumResponse=4*1024*1024-8192
    static func validateContext(_ context:ScreeningManagement)throws {
        try context.validate()
        guard context.localSandbox != true else{throw ChengluError.message("官网管理通道不接受本机沙箱地址。")}
        try validateAuthority(origin:context.origin,key:context.publicKeyPEM)
    }
    static func validateAuthority(origin:String,key:String)throws {
        try ScreeningManagement.validateAuthority(origin:origin,publicKeyPEM:key)
        guard let host=URLComponents(string:origin)?.host?.lowercased(),
              !["claude.ai","claude.com","anthropic.com","claudeusercontent.com"].contains(where:{host==$0 || host.hasSuffix("."+$0)}) else{throw ChengluError.message("管理通道只能访问已配置官网，不能用于 Claude 登录或业务流量。")}
    }
    func validate()throws {
        try Self.validateContext(context)
        try Self.validateTransport(address:address,interface:interface)
    }
    static func validateTransport(address:String,interface:String)throws {
        guard IPv4.isPublicAddress(address),!isClaudeAddress(address),interface.range(of:#"^(en|bridge)[0-9]{1,4}$"#,options:.regularExpression) != nil else{throw ChengluError.message("官网管理通道的 IPv4 或物理接口无效。")}
    }
    static func isClaudeAddress(_ value:String)->Bool {
        guard IPv4.isAddress(value) else{return false}
        func number(_ ip:String)->UInt32{ip.split(separator:".").reduce(0){($0<<8)|UInt32($1)!}}
        return PFPolicy.claudeIPv4Ranges.contains{range in let parts=range.split(separator:"/");let bits=UInt32(parts[1])!,mask=UInt32.max << (32-bits);return number(value)&mask==number(String(parts[0]))&mask}
    }
    func curlConfiguration(output:URL)throws->String {
        try validate()
        func q(_ value:String)throws->String {
            guard !value.unicodeScalars.contains(where:{$0.value<32 || $0.value==127}) else{throw ChengluError.message("管理通道参数无效。")}
            return "\""+value.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"")+"\""
        }
        let host=URLComponents(string:context.origin)!.host!
        return try ["silent","fail","ipv4","proto = \"=https\"","connect-timeout = 4","max-time = 10","max-filesize = \(Self.maximumResponse)","proxy = \"\"","noproxy = \"*\"","interface = "+q("if!"+interface),"resolve = "+q(host+":443:"+address),"header = "+q("Authorization: Bearer "+context.deviceToken),"header = \"Accept: application/json\"","request = \"GET\"","url = "+q("https://"+host+"/api/client/device/config"),"output = "+q(output.path)].joined(separator:"\n")+"\n"
    }
    func envelope(_ response:Data,minimumRevision:Int)throws->SignedEnvelope {
        guard response.count<=Self.maximumResponse,let object=try JSONSerialization.jsonObject(with:response) as? [String:Any],let raw=object["data"] else{throw ChengluError.message("官网配置响应无效。")}
        let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:JSONSerialization.data(withJSONObject:raw))
        let config=try ManagedConfig.verify(envelope,publicKeyPEM:context.publicKeyPEM,deviceID:context.deviceID,minimumRevision:minimumRevision)
        guard config.mode=="website-managed" else{throw ChengluError.message("官网管理通道不接受沙箱授权。")}
        return envelope
    }
}

struct WebsiteBootstrapResult {
    let owner:UInt32
    let requestID:UUID
    let createdAt:Date
    let envelope:SignedEnvelope
    func read(uid:UInt32,id:String?,now:Date=Date())throws->SignedEnvelope {
        guard uid==owner,id.flatMap(UUID.init(uuidString:))==requestID,now>=createdAt,now.timeIntervalSince(createdAt)<=60 else{throw ChengluError.message("官网配置结果已过期或不属于本次请求。")}
        return envelope
    }
}
