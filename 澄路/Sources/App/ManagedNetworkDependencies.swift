import Foundation

extension ManagedNetworkModel.Dependencies {
    @MainActor static var live:Self {
        Self(start:{await BusinessRuntime.shared.start()},identity:{
            let raw=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
            guard let id=UUID(uuidString:raw) else{throw ChengluError.message("请先激活绑定本机。")}
            return ManagedNetworkModel.Identity(deviceID:id.uuidString.lowercased(),keyPEM:try BusinessRuntime.shared.publicKey(),mode:BusinessRuntime.shared.websiteManaged ? "website-managed" : "local-sandbox")
        },request:{deviceID,body in
            guard let id=UUID(uuidString:deviceID) else{throw ChengluError.message("设备编号无效。")}
            let token=try KeychainStore.get(id,allowInteraction:false)
            return try await BusinessRuntime.shared.request("/device/network-status",token:token,body:body)
        })
    }
}
