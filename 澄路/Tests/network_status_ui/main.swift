import AppKit
import SwiftUI
import Foundation
import CryptoKit

@MainActor final class Fixture:ObservableObject {
 @Published var presented=true
 let key=Curve25519.Signing.PrivateKey(),device=UUID().uuidString.lowercased(),license=UUID().uuidString.lowercased(),id=UUID().uuidString.lowercased()
 var scenario="active",calls=0,hold=false,held:CheckedContinuation<Void,Never>?
 var pem:String {"-----BEGIN PUBLIC KEY-----\n"+(Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00])+key.publicKey.rawRepresentation).base64EncodedString()+"\n-----END PUBLIC KEY-----"}
 var dependencies:ManagedNetworkModel.Dependencies {
  .init(start:{},identity:{[self] in .init(deviceID:device,keyPEM:pem,mode:"website-managed")},request:{[self] _,body in
   calls+=1
   if hold{await withCheckedContinuation{held=$0}}
   if scenario=="error"{throw ChengluError.message("PRIVATE_CREDENTIAL_MUST_NOT_APPEAR")}
   let ms=Date().timeIntervalSince1970*1000
   var item:[String:Any]=["id":id,"name":"隔离验收 · 固定出口","expectedIPv4":"8.8.4.4","testOnly":true,"entitlement":scenario=="revoked" || scenario=="stopped" ? "revoked":"active","state":scenario=="stopped" ? "stopped":"active","policy":["monthlyBytes":1000000000,"rateMbps":20,"connections":3,"overage":"suspend","existingConnections":"disconnect","graceSeconds":NSNull(),"video":"unspecified","downloads":"allowed"],"authority":"local-owner-unix-socket","checkedAt":scenario=="stale" ? ms-14500:ms,"leaseExpiresAt":ms+80000,"usage":["period":"2026-12","uploadBytes":123456,"downloadBytes":234567],"connections":scenario=="stopped" ? 0:2,"enabled":scenario != "stopped"]
   item["diagnostics"]=["clientEntry":["state":"observed","measuredAt":ms],"entryExit":["state":"same-host","measuredAt":ms],"exitTarget":["state":"http-denied","httpStatus":403,"measuredAt":ms]]
   if scenario=="upstream"{item["diagnostics"]=["clientEntry":["state":"observed","measuredAt":ms],"entryExit":["state":"upstream-denied","measuredAt":ms],"exitTarget":["state":"upstream-unavailable","measuredAt":ms]]}
   if scenario=="quota",var policy=item["policy"] as? [String:Any]{policy["monthlyBytes"]=8;policy["overage"]="notify";item["policy"]=policy}
   let payload=try JSONSerialization.data(withJSONObject:["schema":1,"topic":"device-network","mode":"website-managed","deviceId":device,"licenseId":license,"nonce":body["nonce"]!,"issuedAt":ms,"expiresAt":ms+30000,"items":scenario=="empty" ? []:[item]])
   return try JSONSerialization.data(withJSONObject:["payload":payload.base64EncodedString(),"signature":key.signature(for:payload).base64EncodedString(),"keyId":"fixture"])
  })
 }
}
struct FixtureRoot:View {
 @ObservedObject var fixture:Fixture
 var body:some View {Text("自营网络原生窗口隔离验收").frame(width:900,height:760).sheet(isPresented:$fixture.presented){ManagedNetworkView(dependencies:fixture.dependencies)}}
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
@main struct NetworkStatusUI {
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
        let state="network-state-"+fixture.id,meter="network-meter-"+fixture.id,unknown="network-unknown-"+fixture.id
        func label(_ id:String)->String{let e=element(id);return e?.accessibilityLabel() ?? e?.accessibilityValue() as? String ?? ""}
        try await wait("measured row"){element(meter) != nil}
        try check("actual native card renders verified ingress status",label(state)=="入口接入已确认")
        try check("actual usage appears without local traffic counter",label(meter).contains("当前连接 2"))
        try await wait("target denial text"){label("network-hop-target-"+fixture.id).contains("不等于全网断线")}
        try check("actual target rejection stays separate from whole-network state",label("network-hop-target-"+fixture.id).contains("不等于全网断线") && label(state)=="入口接入已确认")
        try check("same-host observation never claims public exit verified",label("network-hop-exit-"+fixture.id).contains("公网出口 IP 仍需另行核验"))
        try snapshot("01-measured",to:folder)
        fixture.scenario="upstream";try press("network-refresh")
        try await wait("upstream denial text"){label("network-hop-exit-"+fixture.id).contains("未回退直连")}
        try check("upstream denial and untested target are distinct in native view",label("network-hop-exit-"+fixture.id).contains("未回退直连") && label("network-hop-target-"+fixture.id).contains("尚未完成 Claude 探测"))
        fixture.scenario="quota";try press("network-refresh")
        try await wait("soft quota banner"){element("network-quota-"+fixture.id) != nil}
        try check("actual quota banner retains active access",label("network-quota-"+fixture.id).contains("继续接入") && label(state)=="入口接入已确认")
        fixture.scenario="revoked";try press("network-refresh")
        try await wait("revoked but enabled"){label(state)=="权益已停止，入口停用待确认"}
        try check("revoked receipt never claims controller has stopped",element(meter) != nil)
        fixture.scenario="stopped";try press("network-refresh")
        try await wait("stopped acknowledgement"){label(state)=="服务端已确认停止"}
        try check("zero connections shown only from signed stopped receipt",label(meter).contains("当前连接 0"))
        try snapshot("02-stopped",to:folder)
        fixture.scenario="stale";try press("network-refresh")
        try await wait("timeline expires receipt without response"){element(unknown) != nil}
        try check("stale row replaces measured values with unknown",element(meter)==nil && label(state).contains("未知"))
        try check("stale authority hides target evidence in actual UI",label("network-hop-target-"+fixture.id).contains("未知"))
        fixture.scenario="error";try press("network-refresh")
        try await wait("request error"){element("network-issue") != nil}
        try check("failure removes old card and redacts error",element(state)==nil && !label("network-issue").contains("PRIVATE_CREDENTIAL"))
        try snapshot("03-unknown",to:folder)
        fixture.scenario="empty";try press("network-refresh")
        try await wait("empty assignments"){element("network-empty") != nil}
        try check("empty result has explicit state",element(state)==nil)
        fixture.hold=true;fixture.scenario="active";try press("network-refresh")
        try await wait("held request"){fixture.held != nil}
        try check("in-flight refresh disabled",element("network-refresh")?.isAccessibilityEnabled()==false)
        try press("network-close")
        try await wait("sheet closed"){!fixture.presented}
        fixture.held?.resume();fixture.held=nil
        try await Task.sleep(nanoseconds:150_000_000)
        try check("late response does not resurrect dismissed sheet",element(state)==nil && element("network-close")==nil)
    }
    @MainActor static func main(){
        guard CommandLine.arguments.count==2 else{fputs("output folder required\n",stderr);exit(2)}
        let folder=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        do{try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)}catch{fputs("cannot create output folder\n",stderr);exit(2)}
        let app=NSApplication.shared;app.setActivationPolicy(.accessory)
        // Request the accessibility tree only for this isolated test process.
        _ = app.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),with:NSNumber(value:true),with:"AXEnhancedUserInterface")
        let fixture=Fixture(),window=NSWindow(contentRect:NSRect(x:120,y:120,width:900,height:720),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title="澄路网络窗口隔离验收";window.contentView=NSHostingView(rootView:FixtureRoot(fixture:fixture));window.orderFront(nil)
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
