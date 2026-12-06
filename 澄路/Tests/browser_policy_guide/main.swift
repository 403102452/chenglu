import SwiftUI
import AppKit

@main struct BrowserGuideTests {
 @MainActor static func main()async throws {
  setbuf(stdout,nil);NSApplication.shared.setActivationPolicy(.prohibited)
  var checks=0
  func check(_ ok:Bool,_ name:String){precondition(ok,name);checks+=1;print("PASS "+name)}
  let file=URL(fileURLWithPath:"/tmp/fixture-browser-guide/浏览器-WebRTC.mobileconfig")
  var exists=false,opens=[URL](),reveals=[URL](),openOK=true,configured=false
  let effects=BrowserPolicyGuideModel.Effects(prepare:{exists=true;return file},exists:{_ in exists},open:{opens.append($0);return openOK},reveal:{reveals.append($0)},read:{[.init(id:"fixture",name:"Edge",configured:configured)]})
  let model=BrowserPolicyGuideModel(effects:effects)
  check(model.file==nil && model.checkedAt==nil,"initial state does not imply download or installed policy")
  model.prepare()
  check(model.file==file && opens==[file] && model.message.contains(BrowserPolicyProfile.displayName),"generation names file and opens exactly that profile")
  check(model.message.contains("安装仍需你确认"),"opening does not claim installation")
  model.reveal();check(reveals==[file],"Finder reveal targets generated file")
  model.settings();check(opens.last==BrowserPolicyGuideModel.settingsURL && opens.last?.absoluteString.contains("Profiles-Settings.extension")==true,"settings action targets profile pane not home")
  openOK=false;model.settings();check(model.issue.contains("通用 → 设备管理"),"failed settings link retains precise manual route")
  model.prepare();check(model.file==file && model.issue.contains("Finder"),"open failure keeps recoverable generated file")
  exists=false;model.reveal();check(model.file==nil && model.issue.contains("已不存在"),"missing file offers regeneration")
  model.refresh();check(model.statuses.count==1 && !model.statuses[0].configured,"readback rejects missing policy")
  configured=true;model.refresh();check(model.statuses[0].configured && model.checkedAt != nil,"readback reports actual browser policy independently")
  let profile=try PropertyListSerialization.propertyList(from:BrowserPolicyProfile.make(),format:nil) as! [String:Any]
  check(profile["PayloadDisplayName"] as? String==BrowserPolicyProfile.displayName && profile["PayloadRemovalDisallowed"] as? Bool==false,"install name matches actual removable payload")
  check((profile["PayloadContent"] as? [[String:Any]])?.allSatisfy{$0["PayloadType"] as? String=="com.apple.ManagedClient.preferences"}==true,"generated artifact contains browser preferences only")
  openOK=true;model.prepare();configured=false;model.refresh()
  let out=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("test-output/browser-policy-guide")
  try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
  for dark in [false,true] {
   let width:CGFloat=dark ? 560:840
   let view=NSHostingView(rootView:BrowserPolicyGuide(guide:model).padding(24).frame(width:width).background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,dark ? .dark:.light))
   let window=NSWindow(contentRect:NSRect(x:0,y:0,width:width,height:1300),styleMask:[.titled],backing:.buffered,defer:false);window.contentView=view
   view.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
   let size=view.fittingSize;view.setFrameSize(size);window.setContentSize(size)
   try await Task.sleep(nanoseconds:70_000_000);view.layoutSubtreeIfNeeded()
   check(size.width<=width+1 && size.height>600,"guide fits \(Int(width))pt width with full instructions")
   if let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds){view.cacheDisplay(in:view.bounds,to:bitmap);try bitmap.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent(dark ? "guide-dark.png":"guide-light.png"))}
   window.orderOut(nil)
  }
  print("All \(checks) browser guide checks passed; no real profile generation, installation, settings or browser actions")
 }
}
