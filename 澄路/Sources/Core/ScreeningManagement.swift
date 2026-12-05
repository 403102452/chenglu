import Foundation
import CryptoKit

/// One fixed-purpose request through the currently selected screening proxy.
/// This does not grant PF exceptions or expose the probe's proxy credentials.
struct ScreeningManagement:Codable {
    let origin:String
    let publicKeyPEM:String
    let deviceID:String
    let deviceToken:String
    var localSandbox:Bool?=nil
    func validate()throws {
        try Self.validateAuthority(origin:origin,publicKeyPEM:publicKeyPEM,localSandbox:localSandbox==true)
        guard UUID(uuidString:deviceID) != nil,deviceToken.range(of:#"^[A-Za-z0-9_-]{32,200}$"#,options:.regularExpression) != nil else{throw ChengluError.message("保护态查询的设备凭据无效。")}
    }
    static func validateAuthority(origin:String,publicKeyPEM:String,localSandbox:Bool=false)throws {
        let u=URLComponents(string:origin)
        let host=u?.host ?? ""
        let website=origin.utf8.count<=2048 && !origin.unicodeScalars.contains(where:{$0.value<=32 || $0.value==127}) && u?.scheme=="https" && u?.user==nil && u?.password==nil && u?.query==nil && u?.fragment==nil && (u?.path.isEmpty==true || u?.path=="/") && (u?.port==nil || u?.port==443) && host.range(of:#"^[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?$"#,options:.regularExpression) != nil && host.contains(".") && !host.hasSuffix(".local") && host != "localhost" && !IPv4.isAddress(host)
        guard (localSandbox ? origin==LocalScreeningChannel.origin : website),publicKeyPEM.utf8.count<=2000 else{throw ChengluError.message("保护态查询的官网配置无效。")}
        try validatePublicKey(publicKeyPEM)
    }
    static func validatePublicKey(_ publicKeyPEM:String)throws {
        let b64=publicKeyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard let der=Data(base64Encoded:b64),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]) else{throw ChengluError.message("信誉服务公钥无效。")}
        _ = try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32))
    }
    func curlConfiguration(port:Int,credential:String,payload:URL)throws->String {
        try validate()
        guard localSandbox != true,(1024...65535).contains(port),credential.range(of:#"^scan:[A-Fa-f0-9-]{36}$"#,options:.regularExpression) != nil else{throw ChengluError.message("探测代理参数无效。")}
        func quote(_ s:String)throws->String {
            guard !s.unicodeScalars.contains(where:{$0.value<32 || $0.value==127}) else{throw ChengluError.message("管理请求参数无效。")}
            return "\""+s.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"")+"\""
        }
        let url=origin.trimmingCharacters(in:CharacterSet(charactersIn:"/"))+"/api/client/device/screening-reputation"
        return try ["silent","fail","ipv4","proto = \"=https\"","connect-timeout = 5","max-time = 12","max-filesize = 8192","noproxy = \"\"",
                    "proxy = \"http://127.0.0.1:\(port)\"","proxy-user = "+quote(credential),"header = "+quote("Authorization: Bearer "+deviceToken),
                    "header = \"Content-Type: application/json\"","request = \"POST\"","data-binary = "+quote("@"+payload.path),"url = "+quote(url)].joined(separator:"\n")+"\n"
    }
    @MainActor func query(ip:String,report:NodeScreeningReport,port:Int,credential:String,folder:URL)async throws->SignedEnvelope {
        try validate()
        guard IPv4.isPublicAddress(ip),report.target == .claude else{throw ChengluError.message("信誉检测出口无效。")}
        if localSandbox==true{return try await LocalScreeningChannel.query(context:self,ip:ip,report:report,port:port,credential:credential,folder:folder)}
        let id=UUID().uuidString,body=folder.appendingPathComponent("reputation-"+id+".json"),config=folder.appendingPathComponent("reputation-"+id+".curl")
        defer{try? FileManager.default.removeItem(at:body);try? FileManager.default.removeItem(at:config)}
        try PrivateFiles.write(JSONSerialization.data(withJSONObject:["ip":ip,"reportId":report.id.uuidString,"sourceDigest":report.sourceDigest]),to:body)
        try PrivateFiles.write(Data(curlConfiguration(port:port,credential:credential,payload:body).utf8),to:config)
        // No redirects, inherited proxy bypass, verbose logging or secrets in argv.
        let result=try await CancellableCommand.run("/usr/bin/curl",["--disable","--config",config.path],timeout:14)
        guard result.status==0,let object=try JSONSerialization.jsonObject(with:Data(result.output.utf8)) as? [String:Any],let raw=object["data"] else{throw ChengluError.message("信誉服务暂不可用，此出口尚未准入。")}
        let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:JSONSerialization.data(withJSONObject:raw))
        _ = try NodeReputationReceipt.verify(envelope,keyPEM:publicKeyPEM,deviceID:deviceID,report:report,ip:ip)
        return envelope
    }
}

/// Reserve spaced starts across all six groups; the server remains authoritative
/// for its per-device quota, including requests from other clients.
struct ScreeningManagementPacer {
    private var next:TimeInterval=0
    mutating func delay(now:TimeInterval)->TimeInterval {
        let start=max(now,next);next=start+6
        return start-now
    }
}
