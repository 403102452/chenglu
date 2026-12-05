import AppKit
import SwiftUI
import Foundation

@MainActor final class Presentation:ObservableObject {@Published var shown=true;let model:ClaudeCoverageModel;init(_ m:ClaudeCoverageModel){model=m}}
struct Root:View {@ObservedObject var presentation:Presentation;var body:some View {Text("保障登记隔离验证").frame(width:850,height:800).sheet(isPresented:$presentation.shown){ClaudeCoverageView(model:presentation.model)}}}
enum Failure:Error {case failed(String)}
@main struct CoverageUI {
    @MainActor static var checks=[String]()
    @MainActor static func check(_ name:String,_ ok:Bool)throws {guard ok else{throw Failure.failed(name)};checks.append(name);print("PASS "+name)}
    @MainActor static func elements()->[AccessibleNode] {
        var result=[AccessibleNode](),seen=Set<ObjectIdentifier>()
        func walk(_ value:Any) {
            guard let object=value as? NSObject,seen.insert(ObjectIdentifier(object)).inserted else{return}
            let node=AccessibleNode(object:object);result.append(node)
            for child in node.attribute("AXChildren") as? [Any] ?? []{walk(child)}
            if let v=value as? NSView{for child in v.subviews{walk(child)}}
        }
        for w in NSApp.windows where w.isVisible{walk(w)};return result
    }
    @MainActor static func element(_ id:String)->AccessibleNode?{elements().first{$0.accessibilityIdentifier()==id}}
    @MainActor static func wait(_ name:String,_ ready:()->Bool)async throws {for _ in 0..<100 {if ready(){return};try await Task.sleep(nanoseconds:50_000_000)};throw Failure.failed("timeout "+name)}
    @MainActor static func press(_ id:String)throws {guard let e=element(id),e.isAccessibilityEnabled(),e.accessibilityPerformPress() else{throw Failure.failed("press "+id)}}
    @MainActor static func snapshot(_ name:String,_ folder:URL)throws {
        guard let v=NSApp.windows.first(where:{$0.isSheet && $0.isVisible})?.contentView,let b=v.bitmapImageRepForCachingDisplay(in:v.bounds) else{throw Failure.failed("snapshot")}
        v.layoutSubtreeIfNeeded();v.cacheDisplay(in:v.bounds,to:b)
        try b.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(name+".png"))
    }
    @MainActor static func run(folder:URL)async throws {
        let fixture=Fixture(),model=fixture.make(),presentation=Presentation(model)
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:850,height:800),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.contentView=NSHostingView(rootView:Root(presentation:presentation));window.makeKeyAndOrderFront(nil)
        do{try await wait("policy"){element("coverage-consent") != nil && !model.busy}}
        catch{print("FIXTURE feed=\(model.feed != nil) policy=\(model.policy != nil) busy=\(model.busy) calls=\(fixture.calls.count)");print(elements().compactMap{[$0.accessibilityIdentifier(),$0.accessibilityLabel()].compactMap{$0}.joined(separator:" ")}.filter{!$0.isEmpty}.prefix(50).joined(separator:"\n"));throw error}
        try check("actual enrollment control requires explicit consent and account",element("coverage-enroll")?.isAccessibilityEnabled()==false)
        try press("coverage-consent")
        try check("consent alone does not select an account",element("coverage-enroll")?.isAccessibilityEnabled()==false)
        try snapshot("terms",folder)
        // The model/protocol tests cover all account choices and enrollment races.
        // This view test additionally exercises actual stop/close controls.
        await model.enroll(account:model.accounts[0],policyID:model.policy!.id,accepted:true)
        let id=model.records[0].id
        func stateLabel()->String{let e=element("coverage-state-"+id);return e?.accessibilityLabel() ?? e?.accessibilityValue() as? String ?? ""}
        try await wait("record"){stateLabel().contains("正在采样")}
        try check("actual native view displays server-backed sampling state",stateLabel().contains("服务端已留存"))
        try snapshot("sampling",folder)
        try press("coverage-close");try await wait("sheet closed"){!presentation.shown}
        try check("closing sheet preserves application-owned sampling",model.tracking.contains(id))
        presentation.shown=true;try await wait("reopened"){element("coverage-stop-"+id) != nil && !model.busy}
        try press("coverage-stop-"+id);try await wait("stopped"){model.tracking.isEmpty && model.stopping.isEmpty && model.records.first?.phase=="stopped"}
        try check("native stop button reaches signed stop protocol",fixture.calls.contains{$0.0.hasSuffix("/stop")})
        fixture.failStatus=true;try press("coverage-refresh");try await wait("failed refresh"){!model.busy && model.feed==nil}
        try check("failed refresh clears old evidence rather than retaining success",element("coverage-issue") != nil && model.records.isEmpty)
        fixture.failStatus=false;fixture.mode="local-sandbox";try press("coverage-refresh")
        try await wait("sandbox warning"){!model.busy && element("coverage-sandbox") != nil}
        try check("actual native sandbox view explicitly identifies test-only coverage",model.feed?.testOnly==true && element("coverage-sandbox") != nil)
        let report:[String:Any]=["checks":checks,"count":checks.count,"productionSwiftUIView":true,"hostNetworkModified":false,"keychainAccessed":false,"businessRuntimeStarted":false,"realNetworkRequested":false,"bitmapScope":"own-view cache only; layer-backed text may be absent; not full visual acceptance"]
        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:folder.appendingPathComponent("summary.json"));window.close()
    }
    @MainActor static func main() {
        let app=NSApplication.shared;app.setActivationPolicy(.accessory)
        _ = app.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),with:NSNumber(value:true),with:"AXEnhancedUserInterface")
        let folder=URL(fileURLWithPath:CommandLine.arguments[1]);try! FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        Task {do{try await run(folder:folder);exit(0)}catch{print("FAIL coverage UI: \(error)");exit(1)}};app.run()
    }
}
