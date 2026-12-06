import Foundation
import AppKit

enum BrowserProtection {
    static var profileURL:URL {Paths.root.appendingPathComponent("浏览器-WebRTC.mobileconfig")}
    static let browsers:[(id:String,bundleID:String,name:String,key:String)]=[
        ("com.google.Chrome","com.google.Chrome","Chrome","WebRtcIPHandling"),
        ("com.microsoft.Edge","com.microsoft.edgemac","Edge","WebRtcLocalhostIpHandling"),
        ("com.brave.Browser","com.brave.Browser","Brave","WebRtcIPHandling"),
        ("org.mozilla.firefox","org.mozilla.firefox","Firefox","Preferences")]
    static func prepare(_ id:String)throws->URL {
        guard id=="all" || browsers.contains(where:{$0.id==id}) else{throw ChengluError.message("浏览器策略标识无效。")}
        let file=profileURL
        try PrivateFiles.write(BrowserPolicyProfile.make(),to:file);return file
    }
    static func defaultBundleID()->String? {
        guard let url=URL(string:"https://example.com"),let app=NSWorkspace.shared.urlForApplication(toOpen:url) else{return nil}
        return Bundle(url:app)?.bundleIdentifier
    }
    static func supports(_ bundleID:String?)->Bool {browsers.contains{$0.bundleID==bundleID}}
    static func evidence(bundleID:String?=nil)->(detail:String,configured:Bool) {
        var lines=[String](),complete=true,installed=0
        for browser in browsers where (bundleID==nil || browser.bundleID==bundleID) && NSWorkspace.shared.urlForApplication(withBundleIdentifier:browser.bundleID) != nil {
            installed+=1;CFPreferencesAppSynchronize(browser.id as CFString)
            let forced=CFPreferencesAppValueIsForced(browser.key as CFString,browser.id as CFString)
            let configured:Bool
            if browser.id=="org.mozilla.firefox" {
                let values=CFPreferencesCopyAppValue("Preferences" as CFString,browser.id as CFString) as? [String:[String:Any]] ?? [:]
                configured=forced && CFPreferencesCopyAppValue("EnterprisePoliciesEnabled" as CFString,browser.id as CFString) as? Bool==true && BrowserPolicyProfile.firefoxKeys.allSatisfy{values[$0]?["Value"] as? Bool==true && values[$0]?["Status"] as? String=="locked"}
            }else{
                let value=CFPreferencesCopyAppValue(browser.key as CFString,browser.id as CFString) as? String
                let exceptions=CFPreferencesCopyAppValue("WebRtcIPHandlingUrl" as CFString,browser.id as CFString) as? [Any]
                configured=forced && value=="disable_non_proxied_udp" && (exceptions?.isEmpty ?? true)
            }
            complete=complete && configured;lines.append(browser.name+": "+(configured ? "已读到 WebRTC 强制限制策略":"未确认强制策略，或存在例外"))
        }
        let webkit=["com.apple.Safari","com.apple.SafariTechnologyPreview","com.kagi.kagimacOS","com.kagi.kagimacOS.RC"].contains{NSWorkspace.shared.urlForApplication(withBundleIdentifier:$0) != nil}
        if webkit && (bundleID==nil || bundleID=="com.apple.Safari"){lines.append("Safari / WebKit 仍可能暴露局域网候选，建议使用受保护策略约束的 Chrome、Edge 或 Firefox；其他 WebKit 应用需单独实测。")}
        if installed==0{lines.append("未发现受支持的 Chrome、Edge、Brave 或 Firefox。")}
        return (lines.joined(separator:"；"),installed>0 && complete)
    }
}
