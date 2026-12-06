import Foundation

enum BrowserPolicyProfile {
    static let displayName="澄路 · 浏览器 WebRTC 保护"
    static let domains=["com.google.Chrome","com.microsoft.Edge","com.brave.Browser","org.mozilla.firefox"]
    static let firefoxKeys=["media.peerconnection.ice.default_address_only","media.peerconnection.ice.no_host"]
    static func preferences(_ domain:String)->[String:Any] {
        if domain=="org.mozilla.firefox"{return ["EnterprisePoliciesEnabled":true,"Preferences":Dictionary(uniqueKeysWithValues:firefoxKeys.map{($0,["Value":true,"Status":"locked"] as [String:Any])})]}
        return [domain=="com.microsoft.Edge" ? "WebRtcLocalhostIpHandling":"WebRtcIPHandling":"disable_non_proxied_udp"]
    }
    static func make()throws->Data {
        let identifier="com.fengyu.chenglu.browser.all"
        let content=Dictionary(uniqueKeysWithValues:domains.map{($0,["Forced":[["mcx_preference_settings":preferences($0)]]])})
        let profile:[String:Any]=["PayloadType":"Configuration","PayloadVersion":1,"PayloadIdentifier":identifier,"PayloadUUID":UUID().uuidString,"PayloadDisplayName":displayName,"PayloadOrganization":"澄路本机客户端","PayloadScope":"User","PayloadRemovalDisallowed":false,"PayloadDescription":"覆盖 Chrome、Edge、Brave、Firefox 的 WebRTC 限制。可能影响音视频通话；不包含证书、VPN、远程管理或账户。可在系统设置移除。","PayloadContent":[["PayloadType":"com.apple.ManagedClient.preferences","PayloadVersion":1,"PayloadIdentifier":identifier+".preferences","PayloadUUID":UUID().uuidString,"PayloadContent":content]]]
        return try PropertyListSerialization.data(fromPropertyList:profile,format:.xml,options:0)
    }
}
