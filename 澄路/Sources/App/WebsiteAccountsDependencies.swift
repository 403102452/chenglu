import Foundation
import AppKit

extension WebsiteAccountsModel.Dependencies {
    @MainActor static var live:Self {
        Self(start:{await BusinessRuntime.shared.start()},request:{path,body in
            let value=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
            guard let id=UUID(uuidString:value) else{throw ChengluError.message("请先激活绑定本机。")}
            let token=try KeychainStore.get(id,allowInteraction:false)
            let raw=try await BusinessRuntime.shared.request(path,token:token,body:body)
            guard let object=try JSONSerialization.jsonObject(with:raw) as? [String:Any] else{throw ChengluError.message("服务响应无效。")}
            return object
        },status:{try await ProtectionBridge.status()},open:{NSWorkspace.shared.open($0)},copy:{
            NSPasteboard.general.clearContents();NSPasteboard.general.setString($0,forType:.string)
        },webURLAllowed:{url in
            if BusinessRuntime.shared.websiteManaged {
                let authority=try WebsiteAuthority.read(BusinessRuntime.shared.folder)
                guard let origin=URL(string:authority.origin) else{return false}
                return url.scheme==origin.scheme && url.host==origin.host && url.port==origin.port && url.path=="/client-login.html"
            }
            return url.scheme=="http" && url.host=="127.0.0.1" && url.port==19443 && url.path=="/device-login.html"
        },manualURL:{
            if BusinessRuntime.shared.websiteManaged {
                let authority=try WebsiteAuthority.read(BusinessRuntime.shared.folder)
                guard var url=URLComponents(string:authority.origin) else{return nil}
                url.path="/account.html";url.query="view=orders";return url.url
            }
            return BusinessRuntime.origin
        })
    }
}

