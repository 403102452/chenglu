import SwiftUI
import AppKit

@MainActor final class SettingsFixtureState:ObservableObject {@Published var selection=ClientSettingsSelection();@Published var dark=false}
struct SettingsFixture:View {
 @ObservedObject var state:SettingsFixtureState
 @ObservedObject var model:AppModel
 var body:some View {ScrollView{ClientSettingsView(selection:$state.selection).environmentObject(model).padding(24)}.frame(width:920,height:900).background(Style.background).tint(Style.accent).environment(\.colorScheme,state.dark ? .dark:.light)}
}
@main struct SettingsUITests {
 @MainActor static func main(){
  setbuf(stdout,nil)
  guard ProcessInfo.processInfo.environment["CHENGLU_HOME"]?.contains("client-settings-ui-")==true else{fatalError("isolated home required")}
  let app=NSApplication.shared;app.setActivationPolicy(.accessory)
  _ = app.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),with:NSNumber(value:true),with:"AXEnhancedUserInterface")
  let model=AppModel(startBackgroundTasks:false),state=SettingsFixtureState()
  let window=NSWindow(contentRect:NSRect(x:80,y:100,width:920,height:900),styleMask:[.titled],backing:.buffered,defer:false)
  window.title="澄路设置隔离验收";window.contentView=NSHostingView(rootView:SettingsFixture(state:state,model:model));window.orderFront(nil)
  func elements()->[AccessibleNode]{
   var out=[AccessibleNode](),seen=Set<ObjectIdentifier>()
   func walk(_ value:Any){guard let obj=value as? NSObject,seen.insert(ObjectIdentifier(obj)).inserted else{return};let node=AccessibleNode(object:obj);out.append(node);for c in node.attribute("AXChildren") as? [Any] ?? []{walk(c)};if let v=value as? NSView{for c in v.subviews{walk(c)}}};walk(window);return out
  }
  func element(_ id:String)->AccessibleNode?{elements().first{$0.accessibilityIdentifier()==id}}
  func strings()->[String]{elements().compactMap{$0.accessibilityLabel()}+elements().compactMap{$0.accessibilityValue() as? String}}
  var count=0
  func check(_ value:Bool,_ name:String){if !value{print("FAIL "+name);print("SECTION \(state.selection.section)");print(elements().map{($0.accessibilityIdentifier() ?? "-")+" | "+($0.accessibilityLabel() ?? "")}.joined(separator:"\n"));try? render("failure");exit(1)};count+=1;print("PASS "+name)}
  let out=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("test-output/settings-simplification")
  func render(_ name:String)throws{try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true);if let view=window.contentView,let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds){view.layoutSubtreeIfNeeded();view.cacheDisplay(in:view.bounds,to:rep);try rep.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent(name+".png"))}}
  Task{@MainActor in do{
   try await Task.sleep(nanoseconds:500_000_000)
   check(state.selection.section == .general && element("settings-auto-checks") != nil,"default opens common preferences")
   check(!strings().contains("全部模块") && !strings().contains("保存连接偏好"),"all-modules dump and misleading global save removed")
   check(element("settings-save-network")==nil && element("browser-profile-prepare")==nil,"advanced network and browser installer absent from default page")
   let before=model.preferences.automaticChecks ?? true
   check(element("settings-auto-checks")?.accessibilityPerformPress()==true,"common switch is operable")
   try await Task.sleep(nanoseconds:80_000_000)
   let saved=try JSONDecoder().decode(Preferences.self,from:Data(contentsOf:Paths.root.appendingPathComponent("preferences.json")))
   check(model.preferences.automaticChecks == !before && saved.automaticChecks == !before,"common switch saves without global button")
   try render("general-light")
   state.dark=true;try await Task.sleep(nanoseconds:100_000_000);try render("general-dark");state.dark=false
   state.selection = .init(section:.advanced);try await Task.sleep(nanoseconds:150_000_000)
   check(element("settings-save-network")==nil,"advanced groups initially collapsed")
   try render("advanced-collapsed")
   state.selection.group = .network;try await Task.sleep(nanoseconds:120_000_000)
   check(element("settings-save-network")?.isAccessibilityEnabled()==true,"network editor opens only when selected")
   var draft=NetworkSettingsDraft(preferences:model.preferences,options:model.guardOptions);let oldPort=model.preferences.mixedPort
   draft.mixedPort="21345";draft.controllerPort="21346";draft.expectedIP="8.8.8.8"
   check(model.preferences.mixedPort==oldPort,"draft editing cannot mutate live model")
   var invalid=draft;invalid.controllerPort=invalid.mixedPort
   check(model.saveNetworkSettings(invalid) != nil && model.preferences.mixedPort==oldPort,"duplicate ports rejected without mutation")
   invalid=draft;invalid.exceptions="0.0.0.0/0"
   check(model.saveNetworkSettings(invalid) != nil && model.guardOptions.exceptions.isEmpty,"public direct exception rejected")
   invalid=draft;invalid.expectedIP="invalid"
   check(model.saveNetworkSettings(invalid) != nil && model.preferences.mixedPort==oldPort,"invalid exit address rejected")
   model.phase = .connected;try await Task.sleep(nanoseconds:80_000_000)
   check(element("settings-save-network")?.isAccessibilityEnabled()==false && model.saveNetworkSettings(draft) != nil,"UI and action both protect active connection")
   model.phase = .disconnected
   check(model.saveNetworkSettings(draft)==nil,"valid network draft explicitly saves")
   let savedNetwork=try JSONDecoder().decode(Preferences.self,from:Data(contentsOf:Paths.root.appendingPathComponent("preferences.json")))
   check(savedNetwork.mixedPort==21345 && model.guardOptions.expectedExitIPv4=="8.8.8.8","saved parameters persisted for next connection")
   state.selection = .destination(.browser);try await Task.sleep(nanoseconds:150_000_000)
   check(elements().filter{$0.accessibilityIdentifier()=="browser-profile-prepare"}.count==1,"browser setup deep-link has one installation guide")
   check(elements().filter{$0.accessibilityIdentifier()=="settings-browser-test"}.count==1 && !strings().contains("检测默认浏览器"),"browser real-test action deduplicated")
   check(element("settings-browser-test")?.isAccessibilityEnabled()==false,"disconnected browser test explains and respects connection requirement")
   check(ClientSettingsSelection.destination(.time) == .init(section:.advanced,group:.time),"time guidance targets sole advanced section")
   check(ClientSettingsSelection.destination(.backend) == .init(section:.advanced,group:.services),"backend guidance targets sole maintenance section")
   check(ClientSettingsSelection.destination(.authorization).section == .about,"authorization guidance targets account status")
   check(ClientSettingsSelection.destination(.protection).section == .general,"protection guidance no longer offers removed proxy mode")
   print("All \(count) settings checks passed; no real settings, network, processes or installed app changed")
   window.orderOut(nil);exit(0)
  }catch{print("Fixture error: \(error)");exit(1)}}
  app.run()
 }
}
