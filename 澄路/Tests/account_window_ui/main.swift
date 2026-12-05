import AppKit
import SwiftUI
import Foundation

/// This executable hosts the production SwiftUI view, with every external effect
/// replaced. It never constructs AppModel or links the live dependency factory.
@MainActor final class Fixture:ObservableObject {
    @Published var presented=true
    @Published var readable=true
    @Published var status:GuardStatus
    let accountID=UUID().uuidString
    var listFailure=false,webFailure=false,holdWeb=false
    var calls=[String](),opened=[URL](),copied=[String]()
    var poll:CheckedContinuation<[String:Any],Never>?
    var web:CheckedContinuation<[String:Any],Never>?
    init(){
        var s=GuardStatus();s.owner=getuid();s.phase="protected";s.mode="protected";s.firewallLoaded=true
        s.dnsApplied=true;s.ipv6Blocked=true;s.networkConflicts=[];s.exitIPv4="1.1.1.1"
        s.checkedAt=Date();s.networkConflictCheckedAt=Date();s.generation=UUID().uuidString;status=s
    }
    var dependencies:WebsiteAccountsModel.Dependencies {
        .init(start:{},request:{[self] path,body in
            calls.append(path)
            switch path {
            case "/device/ai-accounts":
                if listFailure{throw ChengluError.message("设备已撤销，请重新绑定")}
                return ["accounts":[["id":accountID,"label":"隔离验收账号","email":"ui-fixture@example.test","tier":"测试会员","state":"assigned","expiresAt":Date().addingTimeInterval(3600).timeIntervalSince1970*1000,"hasInvite":true,"loginMode":"magic_link"]]]
            case "/device/ai-accounts/login/start":return ["requestId":"ui-request","email":"ui-fixture@example.test","loginURL":"https://claude.ai/login","expiresAt":Date().addingTimeInterval(120).timeIntervalSince1970*1000]
            case "/device/ai-accounts/login/poll":return await withCheckedContinuation{poll=$0}
            case "/device/ai-accounts/login/cancel":return ["state":"ended"]
            case "/device/web-login":
                if webFailure{throw ChengluError.message("设备已撤销，请重新绑定")}
                if holdWeb{return await withCheckedContinuation{web=$0}}
                return ticket()
            default:throw ChengluError.message("Unexpected isolated route")
            }
        },status:{[self] in status},open:{[self] url in opened.append(url);return true},copy:{[self] in copied.append($0)},webURLAllowed:{$0.host=="authority.example" && $0.path=="/client-login.html"},manualURL:{URL(string:"https://authority.example/account.html?view=orders")})
    }
    func ticket()->[String:Any]{["url":"https://authority.example/client-login.html#ticket="+String(repeating:"a",count:43),"expiresAt":Date().addingTimeInterval(60).timeIntervalSince1970*1000]}
    func releasePoll(){poll?.resume(returning:["state":"ready","url":"https://claude.ai/magic-link#synthetic-not-a-real-token"]);poll=nil}
}

struct FixtureRoot:View {
    @ObservedObject var fixture:Fixture
    var body:some View {
        VStack{Text("澄路原生界面隔离验收");Text("所有账号、网络状态及外部动作均为替身。").foregroundStyle(.secondary)}
            .frame(width:900,height:720)
            .sheet(isPresented:$fixture.presented){
                WebsiteAccountsView(canOpenPlatform:PreparationPolicy.connection(fixture.status,reachable:fixture.readable,now:Date()) == .ready,
                                    guardStatus:fixture.status,guardStatusReadable:fixture.readable,dependencies:fixture.dependencies)
            }
    }
}

/// AppKit's reparenting proxies expose the informal accessibility API without
/// declaring NSAccessibilityProtocol. Read only this process's objects; no AX
/// permission, external PID, global events or private framework calls are used.
@MainActor struct AccessibleNode {
    let object:NSObject
    func attribute(_ name:String)->Any? {
        let getters=["AXIdentifier":"accessibilityIdentifier","AXTitle":"accessibilityTitle","AXDescription":"accessibilityLabel","AXValue":"accessibilityValue","AXRole":"accessibilityRole","AXChildren":"accessibilityChildren"]
        if let getter=getters[name] {
            let modern=NSSelectorFromString(getter)
            if object.responds(to:modern),let value=object.perform(modern)?.takeUnretainedValue(){return value}
        }
        let selector=NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to:selector) else{return nil}
        return object.perform(selector,with:name)?.takeUnretainedValue()
    }
    func accessibilityIdentifier()->String? {attribute("AXIdentifier") as? String}
    func accessibilityLabel()->String? {(attribute("AXTitle") as? String) ?? (attribute("AXDescription") as? String)}
    func accessibilityValue()->Any? {attribute("AXValue")}
    func booleanMethod(_ name:String)->Bool? {
        let selector=NSSelectorFromString(name)
        guard object.responds(to:selector),let implementation=object.method(for:selector) else{return nil}
        typealias Method = @convention(c) (AnyObject,Selector)->Bool
        return unsafeBitCast(implementation,to:Method.self)(object,selector)
    }
    func isAccessibilityEnabled()->Bool {booleanMethod("isAccessibilityEnabled") ?? (attribute("AXEnabled") as? NSNumber)?.boolValue ?? false}
    func accessibilityPerformPress()->Bool {
        if let result=booleanMethod("accessibilityPerformPress"){return result}
        let selector=NSSelectorFromString("accessibilityPerformAction:")
        guard object.responds(to:selector) else{return false}
        _ = object.perform(selector,with:"AXPress");return true
    }
}

enum TestFailure:Error {case failed(String)}
@main struct AccountWindowUI {
    @MainActor static var checks=[String]()
    @MainActor static func check(_ name:String,_ passed:Bool)throws {
        guard passed else{throw TestFailure.failed(name)}
        checks.append(name);print("PASS "+name)
    }
    @MainActor static func elements()->[AccessibleNode] {
        var result=[AccessibleNode](),seen=Set<ObjectIdentifier>()
        func walk(_ value:Any){
            guard let object=value as? NSObject,seen.insert(ObjectIdentifier(object)).inserted else{return}
            let node=AccessibleNode(object:object);result.append(node)
            for child in node.attribute("AXChildren") as? [Any] ?? []{walk(child)}
            if let view=value as? NSView {for subview in view.subviews{walk(subview)}}
        }
        for window in NSApp.windows where window.isVisible{walk(window)}
        return result
    }
    @MainActor static func element(_ id:String)->AccessibleNode? {
        elements().first{$0.accessibilityIdentifier()==id}
    }
    @MainActor static func wait(_ name:String,_ ready:()->Bool)async throws {
        for _ in 0..<100 {if ready(){return};try await Task.sleep(nanoseconds:50_000_000)}
        throw TestFailure.failed("timeout: "+name)
    }
    @MainActor static func press(_ id:String)throws {
        guard let button=element(id),button.isAccessibilityEnabled(),button.accessibilityPerformPress() else{throw TestFailure.failed("cannot press "+id)}
    }
    @MainActor static func snapshot(_ name:String,to folder:URL)throws {
        guard let window=NSApp.windows.first(where:{$0.isVisible && $0.isSheet}),let view=window.contentView else{throw TestFailure.failed("no sheet to capture")}
        view.layoutSubtreeIfNeeded();view.displayIfNeeded()
        guard let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) else{throw TestFailure.failed("no bitmap")}
        view.cacheDisplay(in:view.bounds,to:bitmap)
        guard let data=bitmap.representation(using:.png,properties:[:]) else{throw TestFailure.failed("no PNG")}
        try data.write(to:folder.appendingPathComponent(name+".png"))
    }
    @MainActor static func exercise(_ fixture:Fixture,folder:URL)async throws {
        let login="account-login-"+fixture.accountID
        try await wait("account loaded"){element(login) != nil}
        try check("production account view renders enabled login and invite",element(login)?.isAccessibilityEnabled()==true && element("account-invite-"+fixture.accountID)?.isAccessibilityEnabled()==true)
        try check("view loading performs no browser or clipboard side effects",fixture.opened.isEmpty && fixture.copied.isEmpty)
        try snapshot("01-account-ready",to:folder)
        try press(login)
        try await wait("waiting for official mail"){fixture.poll != nil && element("accounts-cancel-wait") != nil}
        try check("waiting disables duplicate account actions",element(login)?.isAccessibilityEnabled()==false)
        try check("only email copied and official login page requested",fixture.copied==["ui-fixture@example.test"] && fixture.opened.map(\.absoluteString)==["https://claude.ai/login"])
        try snapshot("02-waiting",to:folder)
        try press("accounts-cancel-wait")
        try await wait("cancel reaches gateway"){fixture.calls.contains("/device/ai-accounts/login/cancel")}
        fixture.releasePoll()
        try await wait("cancelled wait disappears"){element("accounts-cancel-wait")==nil && element(login)?.isAccessibilityEnabled()==true}
        try check("cancelled late magic link never opens",fixture.opened.count==1)

        try press(login)
        try await wait("second pending poll"){fixture.poll != nil}
        fixture.status.phase="paused"
        try await wait("paused state disables login and cancels wait"){element(login)?.isAccessibilityEnabled()==false && element("accounts-cancel-wait")==nil}
        fixture.releasePoll();try await Task.sleep(nanoseconds:100_000_000)
        try check("live protection changes reach the presented sheet",fixture.calls.filter{$0=="/device/ai-accounts/login/cancel"}.count==2 && fixture.opened.count==2)
        try snapshot("03-protection-paused",to:folder)
        fixture.status.phase="protected";fixture.readable=false
        try await Task.sleep(nanoseconds:100_000_000)
        try check("unreadable protection cannot enable login",element(login)?.isAccessibilityEnabled()==false)
        fixture.readable=true
        try await wait("restored protection enables login"){element(login)?.isAccessibilityEnabled()==true}

        try press(login)
        try await wait("conflict pending poll"){fixture.poll != nil}
        fixture.status.networkConflicts=["isolated VPN fixture"]
        try await wait("conflict cancels pending login"){element(login)?.isAccessibilityEnabled()==false && element("accounts-cancel-wait")==nil}
        fixture.releasePoll();try await Task.sleep(nanoseconds:100_000_000)
        try check("new VPN conflict discards late magic link",fixture.calls.filter{$0=="/device/ai-accounts/login/cancel"}.count==3 && fixture.opened.count==3)
        fixture.status.networkConflicts=[]
        try await wait("conflict resolved"){element(login)?.isAccessibilityEnabled()==true}

        fixture.listFailure=true;try press("accounts-refresh")
        try await wait("revoked account load clears cards"){element(login)==nil && element("accounts-issue") != nil}
        try check("revoked device error is visible",element("accounts-issue")?.accessibilityLabel()?.contains("撤销")==true || (element("accounts-issue")?.accessibilityValue() as? String)?.contains("撤销")==true)
        fixture.webFailure=true;try press("accounts-orders")
        try await wait("website access error displayed"){let issue=element("accounts-issue");return (issue?.accessibilityLabel() ?? issue?.accessibilityValue() as? String ?? "").contains("绑定已失效")}
        try snapshot("04-authorization-error",to:folder)
        try press("accounts-manual")
        try check("manual customer center stays on configured URL without ticket",fixture.opened.last?.absoluteString=="https://authority.example/account.html?view=orders")

        fixture.webFailure=false;fixture.holdWeb=true;try press("accounts-orders")
        try await wait("web ticket in flight"){fixture.web != nil && element("accounts-orders")?.isAccessibilityEnabled()==false}
        try check("all automatic handoff buttons disabled during request",element("accounts-renew")?.isAccessibilityEnabled()==false && element("accounts-tickets")?.isAccessibilityEnabled()==false)
        let opens=fixture.opened.count
        try press("accounts-close")
        try await wait("actual sheet dismissed"){!fixture.presented && element("accounts-close")==nil}
        fixture.web?.resume(returning:fixture.ticket());fixture.web=nil
        try await Task.sleep(nanoseconds:200_000_000)
        try check("closing actual sheet prevents late browser open",fixture.opened.count==opens)
        try check("test used only injected effects",fixture.calls.allSatisfy{$0.hasPrefix("/device/")} && fixture.copied.allSatisfy{$0=="ui-fixture@example.test"})
    }
    @MainActor static func main(){
        guard CommandLine.arguments.count==2 else{fputs("output folder required\n",stderr);exit(2)}
        let folder=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        do{try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)}catch{fputs("cannot create output folder\n",stderr);exit(2)}
        let app=NSApplication.shared;app.setActivationPolicy(.accessory)
        // Request the accessibility tree only for this isolated test process.
        _ = app.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),with:NSNumber(value:true),with:"AXEnhancedUserInterface")
        let fixture=Fixture(),window=NSWindow(contentRect:NSRect(x:120,y:120,width:900,height:720),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title="澄路账号窗口隔离验收";window.contentView=NSHostingView(rootView:FixtureRoot(fixture:fixture));window.orderFront(nil)
        Task{@MainActor in
            do {
                try await exercise(fixture,folder:folder)
                let summary:[String:Any]=["checks":checks,"count":checks.count,"productionSwiftUIView":true,"bitmapScope":"own-view cache only; layer-backed text may be absent; not a full visual acceptance","realBrowserOpened":false,"realClipboardChanged":false,"keychainAccessed":false,"businessRuntimeStarted":false,"hostNetworkModified":false]
                try JSONSerialization.data(withJSONObject:summary,options:[.prettyPrinted,.sortedKeys]).write(to:folder.appendingPathComponent("summary.json"))
                print("\(checks.count) native window UI checks passed; all external effects injected")
                window.orderOut(nil);exit(0)
            }catch {
                fputs("Native UI test failed: \(error)\n",stderr)
                let descriptions=elements().map{["role":$0.attribute("AXRole") as? String ?? "","id":$0.accessibilityIdentifier() ?? "","label":$0.accessibilityLabel() ?? ""]}
                if let data=try? JSONSerialization.data(withJSONObject:descriptions,options:.prettyPrinted){try? data.write(to:folder.appendingPathComponent("failure-elements.json"))}
                try? snapshot("failure",to:folder);window.orderOut(nil);exit(1)
            }
        }
        app.run()
    }
}
