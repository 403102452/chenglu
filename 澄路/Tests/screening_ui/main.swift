import SwiftUI
import AppKit
import Foundation

@main struct ScreeningUI {
 @MainActor static func main() {
  guard ProcessInfo.processInfo.environment["CHENGLU_HOME"]?.contains("screening-ui-")==true else{fatalError("isolated home required")}
  let app=NSApplication.shared;app.setActivationPolicy(.accessory)
  _ = app.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),with:NSNumber(value:true),with:"AXEnhancedUserInterface")
  let model=AppModel(startBackgroundTasks:false),profile=Profile(id:UUID(),name:"隔离测试",source:"fixture",updatedAt:Date(),isSubscription:false)
  let source=Data(#"{"proxies":[{"name":"fixture A","type":"socks5","server":"127.0.0.1","port":12345}]}"#.utf8),row=NodeScreeningResult(id:"line-a",name:"fixture A",verdict:.unknown,reason:"HTTP 403：需要在浏览器确认",ipv4:"8.8.8.8",country:"US",latencies:[0.1,0.1,0.1],httpStatus:403)
  let report=NodeScreeningReport(profileID:profile.id,sourceDigest:NodeScreeningPolicy.digest(source),target:.claude,measuredAt:Date(),results:[row])
  try! PrivateFiles.write(source,to:Paths.profiles.appendingPathComponent(profile.fileName))
  try! PrivateFiles.write(JSONEncoder().encode(report),to:model.screeningFile(profile.id))
  model.profiles=[profile];model.preferences.selectedProfileID=profile.id;model.phase = .connected;model.needsRecovery=false
  model.guardStatus.installed=true;model.guardStatus.phase="protected";model.guardStatus.owner=getuid();model.guardStatus.exitIPv4="8.8.8.8";model.guardStatus.firewallLoaded=true;model.guardStatus.ipv6Blocked=true;model.guardStatus.checkedAt=Date();model.guardStatusReadable=true;model.selectedNode="节点 / fixture A"
  let window=NSWindow(contentRect:NSRect(x:80,y:100,width:900,height:680),styleMask:[.titled],backing:.buffered,defer:false)
  window.title="澄路节点体检隔离验收";window.contentView=NSHostingView(rootView:NodeScreeningView(profile:profile).environmentObject(model));window.orderFront(nil)
  let browserWindow=NSWindow(contentRect:NSRect(x:120,y:120,width:680,height:230),styleMask:[.titled],backing:.buffered,defer:false)
  browserWindow.contentView=NSHostingView(rootView:ScreeningBrowserActions(row:row,report:report).environmentObject(model).padding(20));browserWindow.orderFront(nil)
  func elements()->[AccessibleNode] {
   var found=[AccessibleNode](),seen=Set<ObjectIdentifier>()
   func walk(_ value:Any){guard let object=value as? NSObject,seen.insert(ObjectIdentifier(object)).inserted else{return};let node=AccessibleNode(object:object);found.append(node);for child in node.attribute("AXChildren") as? [Any] ?? []{walk(child)};if let view=value as? NSView{for child in view.subviews{walk(child)}}}
   for w in [window,browserWindow]{walk(w)};return found
  }
  var checks=0
  func check(_ name:String,_ ok:Bool){guard ok else{print("FAIL "+name);print(elements().map{($0.accessibilityIdentifier() ?? "")+":"+($0.accessibilityLabel() ?? "")}.joined(separator:"\n"));exit(1)};checks+=1;print("PASS "+name)}
  func element(_ id:String)->AccessibleNode?{elements().first{$0.accessibilityIdentifier()==id}}
  Task{@MainActor in
   try? await Task.sleep(nanoseconds:700_000_000)
   check("connected scan entry is enabled",element("screening-start")?.isAccessibilityEnabled()==true)
   check("target picker is enabled under full protection",element("screening-target")?.isAccessibilityEnabled()==true)
   let labels=elements().compactMap{$0.accessibilityLabel()} + elements().compactMap{$0.accessibilityValue() as? String}
   check("retired YouTube target is absent",!labels.contains(where:{$0.contains("YouTube")}))
   check("both supported targets are exposed",labels.contains(where:{$0=="Claude"}) && labels.contains(where:{$0=="ChatGPT"}))
   check("403 does not fail line health",labels.contains(where:{$0.contains("线路体检通过")}))
   check("missing reputation is optional",labels.contains(where:{$0.contains("网站访问与 IP 信誉（可选）")}))
   check("same-exit browser action exists",element("screening-browser-open")?.isAccessibilityEnabled()==true)
   check("manual verification is clearly separated",labels.contains(where:{$0.contains("浏览器结果由你确认")}))
   let folder=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent(".local-release/screening-ui")
   try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
   for (name,w) in [("sheet",window),("browser-actions",browserWindow)] {
    if let view=w.contentView,let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) {
     view.layoutSubtreeIfNeeded();view.cacheDisplay(in:view.bounds,to:bitmap)
     if let data=bitmap.representation(using:.png,properties:[:]){try? data.write(to:folder.appendingPathComponent(name+".png"))}
    }
   }
   model.screeningBusy=true
   try? await Task.sleep(nanoseconds:200_000_000)
   check("active scan prevents duplicate scan",element("screening-start")?.isAccessibilityEnabled()==false)
   check("active scan prevents browser handoff",element("screening-browser-open")?.isAccessibilityEnabled()==false)
   model.screeningBusy=false
   model.screeningReport=NodeScreeningReport(profileID:profile.id,sourceDigest:report.sourceDigest,target:.claude,measuredAt:Date().addingTimeInterval(-90000),results:[row])
   try? await Task.sleep(nanoseconds:200_000_000)
   check("expired report disables browser handoff",element("screening-browser-open")?.isAccessibilityEnabled()==false)
   model.guardStatus.phase="idle";model.guardStatus.installed=false;model.phase = .disconnected;model.needsRecovery=false
   model.preferences.notifications=false;model.save()
   var autoRuns=0
   let imported=await model.addProfile(name:"auto import",text:"socks5://127.0.0.1:12345#fixture",subscription:false,screen:{m,p in
    autoRuns+=1
    check("auto check follows durable import",FileManager.default.fileExists(atPath:Paths.profiles.appendingPathComponent(p.fileName).path) && m.profiles.contains(where:{$0.id==p.id}))
    check("import lock released before starting scan",!m.importBusy && m.screeningProfileID==p.id)
    m.screeningFailure="fixture probe failed"
   })
   check("import starts automatic check exactly once",imported && autoRuns==1)
   check("probe failure preserves imported profile",model.selectedProfile?.name=="auto import" && model.screeningFailure=="fixture probe failed")
   if let importedProfile=model.selectedProfile {
    model.loadScreening(importedProfile)
    check("opening result retains actionable failure",model.screeningFailure=="fixture probe failed")
    var newer=report;newer=NodeScreeningReport(profileID:importedProfile.id,sourceDigest:NodeScreeningPolicy.digest(try! Data(contentsOf:Paths.profiles.appendingPathComponent(importedProfile.fileName))),target:.claude,measuredAt:Date(),results:[row])
    try! PrivateFiles.write(JSONEncoder().encode(newer),to:Paths.root.appendingPathComponent("node-screening/\(importedProfile.id.uuidString)-diagnosis.json"))
    model.loadScreening(importedProfile)
    check("automatic baseline survives report reload",model.screeningReport?.id==newer.id && model.profileScreeningSummary(importedProfile).badge=="线路体检通过")
   }
   let invalid=await model.addProfile(name:"invalid",text:"invalid",subscription:false,screen:{_,_ in autoRuns+=1})
   check("invalid import never probes",!invalid && autoRuns==1)
   print("\(checks) native screening UI checks passed; no external actions invoked")
   window.orderOut(nil);browserWindow.orderOut(nil);exit(0)
  }
  app.run()
 }
}
