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
        },automaticLogin:{accountID in
            let before=try await ProtectionBridge.status()
            guard ClaudeAccessPolicy.permits(before,uid:getuid()) else{throw ChengluError.message("请先开启完整防护。")}
            let value=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
            guard let id=UUID(uuidString:value) else{throw ChengluError.message("本机尚未激活。")}
            let token=try KeychainStore.get(id,allowInteraction:false)
            let raw=try await BusinessRuntime.shared.request("/device/ai-accounts/launch",token:token,body:["accountId":accountID])
            guard let result=try JSONSerialization.jsonObject(with:raw) as? [String:Any],let grant=AccountLoginTicket(payload:result,accountID:accountID) else{throw ChengluError.message("自动登录票据无效。")}
            let after=try await ProtectionBridge.status()
            guard ClaudeAccessPolicy.permits(after,uid:getuid()),after.generation==before.generation else{throw ChengluError.message("防护会话发生变化。")}
            let origin:URL
            if BusinessRuntime.shared.websiteManaged {
                let authority=try WebsiteAuthority.read(BusinessRuntime.shared.folder)
                guard let url=URL(string:authority.origin) else{throw ChengluError.message("账号服务地址无效。")};origin=url
            }else{origin=BusinessRuntime.origin}
            try Task.checkCancellation()
            AccountLoginWindow.open(origin:origin,ticket:grant.ticket,accountID:accountID)
        },desktopOpen:{accountID in
            try await ClaudeDesktopEntry.open(accountID:accountID,uid:getuid(),status:{try await ProtectionBridge.status()},accounts:{
                let value=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
                guard let id=UUID(uuidString:value) else{throw ChengluError.message("请先激活绑定本机。")}
                let token=try KeychainStore.get(id,allowInteraction:false)
                let data=try await BusinessRuntime.shared.request("/device/ai-accounts",token:token,body:nil)
                return try JSONDecoder().decode(ClaudeAccountList.self,from:data).accounts
            },launch:{try await ClaudeDesktopLauncher.open()})
        },desktopLogin:{accountID in
            try await ClaudeDesktopLoginWindow.open(accountID:accountID)
        })
    }
}

