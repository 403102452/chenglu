import AppKit
import WebKit

@main struct AccountLoginWindowTests {
    @MainActor static func main()async throws {
        let app=NSApplication.shared;app.setActivationPolicy(.prohibited)
        func status()->GuardStatus {var s=GuardStatus();s.owner=getuid();s.phase="protected";s.mode="protected";s.firewallLoaded=true;s.ipv6Blocked=true;s.dnsApplied=true;s.networkConflicts=[];s.checkedAt=Date();s.networkConflictCheckedAt=Date();return s}
        let stable=status(),ticket=String(repeating:"a",count:43)
        var requests=[String](),loads=0
        let window=AccountLoginWindow(origin:URL(string:"https://fixture.invalid")!,requestOverride:{action,_ in
            requests.append(action)
            if action=="claim"{try await Task.sleep(nanoseconds:8_000_000_000)}
            return [:]
        },protectionStatus:{stable},loadInitialPage:{_ in loads+=1},waitLimit:0.05)
        let card=window.window!.contentView!.subviews.compactMap{$0 as? AccountLoginMailCard}.first!
        let start=Date();window.start(ticket:ticket)
        for _ in 0..<60 {
            if card.title.stringValue=="登录尚未完成"{break}
            try await Task.sleep(nanoseconds:50_000_000)
        }
        precondition(card.title.stringValue=="登录尚未完成" && card.detail.stringValue.contains("超时"))
        precondition(Date().timeIntervalSince(start)<3 && loads==0)
        precondition(!card.closeButton.isHidden && card.countdown.isHidden)
        window.close()
        print("PASS independent watchdog ends a hanging authorization request with visible recovery")
        let invalid=AccountLoginWindow(origin:URL(string:"https://fixture.invalid")!,requestOverride:{action,_ in
            action=="claim" ? ["access_token":ticket,"product_id":"claude","email":"owned@example.test","email_login":true,"expires_at":Date().addingTimeInterval(-1).timeIntervalSince1970] : [:]
        },protectionStatus:{stable},loadInitialPage:{_ in loads+=1})
        let invalidCard=invalid.window!.contentView!.subviews.compactMap{$0 as? AccountLoginMailCard}.first!
        invalid.start(ticket:ticket)
        for _ in 0..<60 {if invalidCard.title.stringValue=="登录尚未完成"{break};try await Task.sleep(nanoseconds:50_000_000)}
        precondition(invalidCard.title.stringValue=="登录尚未完成" && loads==0);invalid.close()
        print("PASS expired grant cannot load a login page")
        let loading=AccountLoginWindow(origin:URL(string:"https://fixture.invalid")!,requestOverride:{action,_ in
            action=="claim" ? ["access_token":ticket,"product_id":"claude","email":"owned@example.test","email_login":true,"expires_at":Date().addingTimeInterval(30).timeIntervalSince1970] : [:]
        },protectionStatus:{stable},loadInitialPage:{_ in loads+=1})
        loading.start(ticket:ticket)
        for _ in 0..<60 {if loads>0{break};try await Task.sleep(nanoseconds:50_000_000)}
        let web=loading.window!.contentView!.subviews.compactMap{$0 as? WKWebView}.first!
        precondition(loads==1 && !web.isHidden)
        loading.webView(web,didFailProvisionalNavigation:nil,withError:NSError(domain:NSURLErrorDomain,code:NSURLErrorTimedOut))
        let loadingCard=loading.window!.contentView!.subviews.compactMap{$0 as? AccountLoginMailCard}.first!
        for _ in 0..<60 {if loadingCard.detail.stringValue.contains("加载失败"){break};try await Task.sleep(nanoseconds:50_000_000)}
        precondition(loadingCard.detail.stringValue.contains("加载失败"));loading.close()
        print("PASS official page is visible while loading and navigation failures end waiting")
        print("All controller fixtures passed; no external requests, mail, credentials or desktop session changes")
    }
}
