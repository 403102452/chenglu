import Foundation

extension ClaudeCoverageModel.Dependencies {
    @MainActor static var live:Self {
        func identity()throws->ClaudeCoverageModel.Identity {
            let raw=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
            guard let id=UUID(uuidString:raw) else{throw ChengluError.message("请先绑定本机设备。")}
            let runtime=BusinessRuntime.shared,token=try KeychainStore.get(id,allowInteraction:false)
            let origin:String
            if runtime.websiteManaged{let a=try WebsiteAuthority.read(runtime.folder);origin=a.origin+"#"+a.instanceId}else{origin=BusinessRuntime.origin.absoluteString}
            return .init(deviceID:id.uuidString.lowercased(),keyPEM:try runtime.publicKey(),origin:origin,tokenDigest:NodeScreeningPolicy.digest(Data(token.utf8)),mode:runtime.websiteManaged ? "website-managed":"local-sandbox")
        }
        return Self(start:{await BusinessRuntime.shared.start()},identity:identity,request:{expected,path,body in
            guard try identity()==expected,let id=UUID(uuidString:expected.deviceID) else{throw ChengluError.message("设备绑定已改变。")}
            let token=try KeychainStore.get(id,allowInteraction:false)
            guard NodeScreeningPolicy.digest(Data(token.utf8))==expected.tokenDigest else{throw ChengluError.message("设备凭据已改变。")}
            return try await BusinessRuntime.shared.request(path,token:token,body:body)
        },status:{try await ProtectionBridge.status()},probe:{port,triple in try await ClaudeCoverageProbe.run(port:port,triple:triple)})
    }
}
